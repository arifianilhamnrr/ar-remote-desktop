import AVFoundation
import Darwin
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var interruptionObserver: NSObjectProtocol?
  private var activeBonjourBrowser: BonjourHostScanner?
  private let micMeter = MicLevelMonitor()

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
      case "getMicGainStatus":
        let session = AVAudioSession.sharedInstance()
        result([
          "settable": session.isInputGainSettable,
          "gain": Double(session.inputGain),
        ])
      case "setMicGain":
        let requested = (call.arguments as? Double) ?? 1.0
        result(self?.setMicrophoneGain(Float(requested)) ?? ["ok": false, "settable": false])
      case "startMicMeter":
        self?.configureReplayKitAudioSession()
        self?.micMeter.start { ok in
          result(ok)
        }
      case "getMicLevel":
        result(self?.micMeter.snapshot() ?? ["level": 0.0, "db": -60.0, "active": false])
      case "stopMicMeter":
        self?.micMeter.stop()
        result(true)
      case "setCameraTorch":
        let args = (call.arguments as? [String: Any]) ?? [:]
        let enabled = (args["enabled"] as? Bool) ?? false
        let level = Float((args["level"] as? Double) ?? 0.85)
        result(self?.setRearTorch(enabled: enabled, level: level) ?? ["ok": false, "hasTorch": false])
      case "getSupportDir":
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        if let url = dir {
          try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
          result(url.path)
        } else {
          result(nil)
        }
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
  /// `.playAndRecord` + `.default` mode (NOT `.voiceChat` earpiece) + `.mixWithOthers`,
  /// matched to 48 kHz and 10 ms IO buffer to minimize resampling & audio jitter.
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
      try? session.setPreferredSampleRate(48_000)
      try? session.setPreferredIOBufferDuration(0.010)
      try session.setActive(true)
      installInterruptionRecovery()
      return true
    } catch {
      NSLog("[ARRemote] AVAudioSession config error: \(error.localizedDescription)")
      return false
    }
  }

  /// Set iOS hardware microphone input gain when supported by the active audio route.
  private func setMicrophoneGain(_ gain: Float) -> [String: Any] {
    let session = AVAudioSession.sharedInstance()
    let clamped = max(0.0, min(1.0, gain))
    guard session.isInputGainSettable else {
      return [
        "ok": false,
        "settable": false,
        "gain": Double(session.inputGain),
      ]
    }
    do {
      try session.setInputGain(clamped)
      return [
        "ok": true,
        "settable": true,
        "gain": Double(session.inputGain),
      ]
    } catch {
      NSLog("[ARRemote] setInputGain error: \(error.localizedDescription)")
      return [
        "ok": false,
        "settable": false,
        "gain": Double(session.inputGain),
      ]
    }
  }

  /// Control the physical rear LED torch (flash) safely with adjustable brightness.
  private func setRearTorch(enabled: Bool, level: Float) -> [String: Any] {
    guard
      let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
      device.hasTorch,
      device.isTorchAvailable
    else {
      return ["ok": false, "hasTorch": false]
    }
    do {
      try device.lockForConfiguration()
      if enabled {
        let clamped = max(0.05, min(1.0, level))
        try device.setTorchModeOn(level: clamped)
      } else {
        device.torchMode = .off
      }
      device.unlockForConfiguration()
      return ["ok": true, "hasTorch": true, "enabled": enabled]
    } catch {
      NSLog("[ARRemote] setTorch error: \(error.localizedDescription)")
      return ["ok": false, "hasTorch": true, "error": error.localizedDescription]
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

/// Lightweight in-memory microphone VU meter using AVAudioEngine input tap.
/// Started ONLY while the Audio Mixer sheet is open and torn down immediately
/// on close so it adds zero overhead during live TikTok ReplayKit broadcasts.
private final class MicLevelMonitor {
  private let lock = NSLock()
  private var engine: AVAudioEngine?
  private var running = false
  private var level: Double = 0.0
  private var db: Double = -60.0

  func start(completion: @escaping (Bool) -> Void) {
    let session = AVAudioSession.sharedInstance()
    switch session.recordPermission {
    case .granted:
      completion(startEngine())
    case .denied:
      completion(false)
    case .undetermined:
      session.requestRecordPermission { [weak self] granted in
        DispatchQueue.main.async {
          completion(granted ? (self?.startEngine() ?? false) : false)
        }
      }
    @unknown default:
      completion(false)
    }
  }

  private func startEngine() -> Bool {
    stop()
    let audioEngine = AVAudioEngine()
    let input = audioEngine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.channelCount > 0, format.sampleRate > 0 else {
      return false
    }

    input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
      guard
        let self = self,
        let channelData = buffer.floatChannelData?[0]
      else { return }
      let frameLength = Int(buffer.frameLength)
      guard frameLength > 0 else { return }

      var sumSquares: Float = 0.0
      for i in 0..<frameLength {
        let s = channelData[i]
        sumSquares += s * s
      }
      let rms = sqrt(sumSquares / Float(frameLength))
      let rawDb = Double(20.0 * log10(max(rms, 1e-5)))
      let clampedDb = max(-60.0, min(0.0, rawDb))
      // Map -54 dB .. -3 dB into a snappy visual 0.0 .. 1.0 VU meter range.
      let normalized = max(0.0, min(1.0, (clampedDb + 54.0) / 51.0))

      self.lock.lock()
      // Light attack/release smoothing so the meter feels responsive without flicker.
      self.level = normalized > self.level
        ? (self.level * 0.25 + normalized * 0.75)
        : (self.level * 0.65 + normalized * 0.35)
      self.db = clampedDb
      self.lock.unlock()
    }

    do {
      audioEngine.prepare()
      try audioEngine.start()
      lock.lock()
      engine = audioEngine
      running = true
      lock.unlock()
      return true
    } catch {
      NSLog("[ARRemote] MicLevelMonitor start error: \(error.localizedDescription)")
      input.removeTap(onBus: 0)
      return false
    }
  }

  func stop() {
    lock.lock()
    let activeEngine = engine
    engine = nil
    running = false
    level = 0.0
    db = -60.0
    lock.unlock()

    if let activeEngine = activeEngine {
      activeEngine.inputNode.removeTap(onBus: 0)
      activeEngine.stop()
    }
  }

  func snapshot() -> [String: Any] {
    lock.lock()
    let result: [String: Any] = [
      "level": level,
      "db": db,
      "active": running,
    ]
    lock.unlock()
    return result
  }
}

/// Native iOS Bonjour (`mDNSResponder`) browser for `_ar-remote._tcp.`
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
