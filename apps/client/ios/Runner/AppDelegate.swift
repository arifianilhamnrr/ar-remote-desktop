import AVFoundation
import Darwin
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var interruptionObserver: NSObjectProtocol?
  private var activeBonjourBrowser: BonjourHostScanner?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "ar.remote/system",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "configureReplayKitAudio":
        let ok = self?.configureReplayKitAudioSession() ?? false
        result(ok)
      case "setWakelock":
        let enabled = (call.arguments as? Bool) ?? false
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = enabled
        }
        result(true)
      case "discoverBonjourHosts":
        let timeoutMs = (call.arguments as? Int) ?? 2500
        DispatchQueue.main.async {
          self?.activeBonjourBrowser?.cancel()
          let scanner = BonjourHostScanner()
          self?.activeBonjourBrowser = scanner
          scanner.scan(timeoutMs: timeoutMs) { [weak self] hosts in
            self?.activeBonjourBrowser = nil
            result(hosts)
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Configure iOS AVAudioSession per docs/ARCHITECTURE.md & docs/GUIDELINES.md (F-24):
  /// `.playAndRecord` + `.default` mode (NOT `.voiceChat` earpiece) + `.mixWithOthers`
  /// so game audio from the laptop AND iPhone microphone both capture cleanly during
  /// TikTok Live ReplayKit Screen Broadcast.
  @discardableResult
  private func configureReplayKitAudioSession() -> Bool {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(
        .playAndRecord,
        mode: .default,
        options: [
          .mixWithOthers,
          .defaultToSpeaker,
          .allowBluetooth,
          .allowBluetoothA2DP,
        ]
      )
      try session.setActive(true)
      installInterruptionRecovery()
      return true
    } catch {
      NSLog("[ARRemote] AVAudioSession config error: \(error.localizedDescription)")
      return false
    }
  }

  private func installInterruptionRecovery() {
    if interruptionObserver != nil { return }
    interruptionObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] notification in
      guard
        let userInfo = notification.userInfo,
        let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
        let type = AVAudioSession.InterruptionType(rawValue: rawType)
      else { return }
      if type == .ended {
        self?.configureReplayKitAudioSession()
      }
    }
  }
}

/// Native iOS Bonjour (`mDNSResponder`) browser for `_ar-remote._tcp.`
/// Works on iOS 14+ with `NSBonjourServices` without requiring Apple's
/// restricted multicast entitlement.
private final class BonjourHostScanner: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
  private let browser = NetServiceBrowser()
  private var resolving: [NetService] = []
  private var resolvedById: [String: [String: Any]] = [:]
  private var completion: (([[String: Any]]) -> Void)?
  private var timer: Timer?

  func scan(timeoutMs: Int, completion: @escaping ([[String: Any]]) -> Void) {
    self.completion = completion
    browser.delegate = self
    browser.searchForServices(ofType: "_ar-remote._tcp.", inDomain: "local.")
    let seconds = max(0.8, Double(timeoutMs) / 1000.0)
    timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
      self?.finish()
    }
  }

  func cancel() {
    timer?.invalidate()
    timer = nil
    browser.stop()
    for service in resolving {
      service.stop()
    }
    resolving.removeAll()
    completion = nil
  }

  private func finish() {
    timer?.invalidate()
    timer = nil
    browser.stop()
    for service in resolving {
      service.stop()
    }
    resolving.removeAll()
    let hosts = Array(resolvedById.values)
    let cb = completion
    completion = nil
    cb?(hosts)
  }

  func netServiceBrowser(
    _ browser: NetServiceBrowser,
    didFind service: NetService,
    moreComing: Bool
  ) {
    service.delegate = self
    resolving.append(service)
    service.resolve(withTimeout: 2.0)
  }

  func netServiceBrowser(
    _ browser: NetServiceBrowser,
    didNotSearch errorDict: [String: NSNumber]
  ) {
    NSLog("[ARRemote] Bonjour search error: \(errorDict)")
    finish()
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    let ipv4s = extractRoutableIpv4s(from: sender.addresses ?? [])
    guard !ipv4s.isEmpty, sender.port > 0 else { return }

    var txtStrings: [String: String] = [:]
    if let txtData = sender.txtRecordData() {
      let dict = NetService.dictionary(fromTXTRecord: txtData)
      for (key, value) in dict {
        if let str = String(data: value, encoding: .utf8) {
          txtStrings[key] = str
        }
      }
    }

    let deviceId = txtStrings["device_id"] ?? sender.name
    let name = txtStrings["name"] ?? sender.name
    let osBadge = txtStrings["os"] ?? "MACOS"

    resolvedById[deviceId] = [
      "device_id": deviceId,
      "name": name,
      "os_badge": osBadge,
      "addresses": ipv4s,
      "port": sender.port,
    ]
  }

  private func extractRoutableIpv4s(from addresses: [Data]) -> [String] {
    var result: [String] = []
    for data in addresses {
      data.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.baseAddress else { return }
        let sa = base.assumingMemoryBound(to: sockaddr.self)
        guard Int32(sa.pointee.sa_family) == AF_INET else { return }
        var sin = base.assumingMemoryBound(to: sockaddr_in.self).pointee
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        if inet_ntop(AF_INET, &sin.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
          let ip = String(cString: buffer)
          if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") && !result.contains(ip) {
            result.append(ip)
          }
        }
      }
    }
    return result
  }
}
