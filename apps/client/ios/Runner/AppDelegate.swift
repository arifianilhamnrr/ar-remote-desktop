import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var interruptionObserver: NSObjectProtocol?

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
