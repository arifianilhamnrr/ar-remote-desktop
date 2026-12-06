import AVFoundation
import CoreImage
import CoreVideo
import Darwin
import Flutter
import Metal
import UIKit
import Vision
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var interruptionObserver: NSObjectProtocol?
  private var routeChangeObserver: NSObjectProtocol?
  private var mediaResetObserver: NSObjectProtocol?
  private var activeBonjourBrowser: BonjourHostScanner?
  private let micMeter = MicLevelMonitor()
  private var segmentedCamera: SegmentedCameraController?
  private let audioQueue = DispatchQueue(label: "ar.remote.audio", qos: .userInitiated)

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let registrar = engineBridge.applicationRegistrar
    segmentedCamera = SegmentedCameraController(textureRegistry: registrar.textures())
    registrar.register(ChatWebViewFactory(), withId: "ar.remote/chat_webview")

    let channel = FlutterMethodChannel(
      name: "ar.remote/system",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "configureReplayKitAudio":
        self?.audioQueue.async {
          let ok = self?.configureReplayKitAudioSession() ?? false
          DispatchQueue.main.async {
            result(ok)
          }
        }
      case "setWakelock":
        let enabled = (call.arguments as? Bool) ?? false
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = enabled
        }
        result(true)
      case "getMicGainStatus":
        self?.audioQueue.async {
          let session = AVAudioSession.sharedInstance()
          let payload: [String: Any] = [
            "settable": session.isInputGainSettable,
            "gain": Double(session.inputGain),
          ]
          DispatchQueue.main.async {
            result(payload)
          }
        }
      case "setMicGain":
        let requested = (call.arguments as? Double) ?? 1.0
        self?.audioQueue.async {
          let payload = self?.setMicrophoneGain(Float(requested)) ?? ["ok": false, "settable": false]
          DispatchQueue.main.async {
            result(payload)
          }
        }
      case "startMicMeter":
        self?.audioQueue.async {
          self?.configureReplayKitAudioSession()
          self?.micMeter.start { ok in
            DispatchQueue.main.async {
              result(ok)
            }
          }
        }
      case "getMicLevel":
        result(self?.micMeter.snapshot() ?? ["level": 0.0, "db": -60.0, "active": false])
      case "stopMicMeter":
        self?.micMeter.stop()
        result(true)
      case "startSegmentedCamera":
        let args = (call.arguments as? [String: Any]) ?? [:]
        let front = (args["front"] as? Bool) ?? true
        let mirrored = (args["mirrored"] as? Bool) ?? true
        let bgMode = (args["bgMode"] as? String) ?? "transparent"
        self?.segmentedCamera?.start(front: front, mirrored: mirrored, bgMode: bgMode) { info in
          result(info)
        }
      case "updateSegmentedCamera":
        let args = (call.arguments as? [String: Any]) ?? [:]
        let front = args["front"] as? Bool
        let mirrored = args["mirrored"] as? Bool
        let bgMode = args["bgMode"] as? String
        self?.segmentedCamera?.update(front: front, mirrored: mirrored, bgMode: bgMode)
        result(true)
      case "stopSegmentedCamera":
        self?.segmentedCamera?.stop()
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
    let center = NotificationCenter.default
    let session = AVAudioSession.sharedInstance()
    if interruptionObserver == nil {
      interruptionObserver = center.addObserver(
        forName: AVAudioSession.interruptionNotification,
        object: session,
        queue: .main
      ) { [weak self] notification in
        guard
          let userInfo = notification.userInfo,
          let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return }
        if type == .ended {
          self?.audioQueue.async {
            self?.configureReplayKitAudioSession()
          }
        }
      }
    }
    if routeChangeObserver == nil {
      routeChangeObserver = center.addObserver(
        forName: AVAudioSession.routeChangeNotification,
        object: session,
        queue: .main
      ) { [weak self] notification in
        guard
          let userInfo = notification.userInfo,
          let rawReason = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
          let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
        else { return }
        // Recover seamlessly when Bluetooth/TWS disconnects, plugs in, or ReplayKit overrides category.
        switch reason {
        case .oldDeviceUnavailable, .newDeviceAvailable, .categoryChange:
          self?.audioQueue.async {
            self?.configureReplayKitAudioSession()
          }
        default:
          break
        }
      }
    }
    if mediaResetObserver == nil {
      mediaResetObserver = center.addObserver(
        forName: AVAudioSession.mediaServicesWereResetNotification,
        object: session,
        queue: .main
      ) { [weak self] _ in
        self?.audioQueue.async {
          self?.configureReplayKitAudioSession()
        }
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

/// On-device Apple Neural Engine (`VNGeneratePersonSegmentationRequest`) + Metal
/// `CIContext` background removal camera rendered directly into a zero-copy
/// `FlutterTexture` with premultiplied BGRA alpha (transparent cutout over game!).
private final class SegmentedCameraController:
  NSObject,
  FlutterTexture,
  AVCaptureVideoDataOutputSampleBufferDelegate
{
  private let textureRegistry: FlutterTextureRegistry
  private let session = AVCaptureSession()
  private let videoQueue = DispatchQueue(label: "ar.remote.segmented.camera", qos: .userInteractive)
  private let pixelLock = NSLock()
  private let stateLock = NSLock()

  private var textureId: Int64 = -1
  private var latestBuffer: CVPixelBuffer?
  private var bufferPool: CVPixelBufferPool?
  private var poolWidth: Int = 0
  private var poolHeight: Int = 0

  private var isFront: Bool = true
  private var isMirrored: Bool = true
  private var bgMode: String = "transparent"
  private var isRunning: Bool = false

  private let sequenceHandler = VNSequenceRequestHandler()
  private var segmentationRequest: AnyObject?
  private let colorSpace = CGColorSpaceCreateDeviceRGB()
  private let ciContext: CIContext = {
    if let device = MTLCreateSystemDefaultDevice() {
      return CIContext(
        mtlDevice: device,
        options: [
          .workingColorSpace: NSNull(),
          .cacheIntermediates: false,
        ]
      )
    }
    return CIContext(options: [.cacheIntermediates: false])
  }()

  init(textureRegistry: FlutterTextureRegistry) {
    self.textureRegistry = textureRegistry
    super.init()
  }

  func start(
    front: Bool,
    mirrored: Bool,
    bgMode: String,
    completion: @escaping ([String: Any]) -> Void
  ) {
    guard #available(iOS 15.0, *) else {
      completion(["ok": false, "reason": "Membutuhkan iOS 15 atau lebih baru"])
      return
    }
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    switch status {
    case .authorized:
      beginCapture(front: front, mirrored: mirrored, bgMode: bgMode, completion: completion)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
        DispatchQueue.main.async {
          guard granted, let self = self else {
            completion(["ok": false, "reason": "Izin kamera ditolak"])
            return
          }
          self.beginCapture(front: front, mirrored: mirrored, bgMode: bgMode, completion: completion)
        }
      }
    default:
      completion(["ok": false, "reason": "Izin kamera belum diaktifkan di Settings"])
    }
  }

  @available(iOS 15.0, *)
  private func beginCapture(
    front: Bool,
    mirrored: Bool,
    bgMode: String,
    completion: @escaping ([String: Any]) -> Void
  ) {
    DispatchQueue.main.async {
      if self.textureId == -1 {
        self.textureId = self.textureRegistry.register(self)
      }
      let registeredId = self.textureId

      self.videoQueue.async {
        self.stateLock.lock()
        self.isFront = front
        self.isMirrored = mirrored
        self.bgMode = bgMode
        self.stateLock.unlock()

        if self.segmentationRequest == nil {
          let req = VNGeneratePersonSegmentationRequest()
          req.qualityLevel = .balanced
          req.outputPixelFormat = kCVPixelFormatType_OneComponent8
          self.segmentationRequest = req
        }

        let configured = self.configureSessionLocked(front: front, mirrored: mirrored)
        if configured {
          if !self.session.isRunning {
            self.session.startRunning()
          }
          self.stateLock.lock()
          self.isRunning = true
          self.stateLock.unlock()
          DispatchQueue.main.async {
            completion([
              "ok": true,
              "textureId": Int(registeredId),
              "width": 540.0,
              "height": 960.0,
            ])
          }
        } else {
          DispatchQueue.main.async {
            completion(["ok": false, "reason": "Gagal membuka kamera iPhone"])
          }
        }
      }
    }
  }

  func update(front: Bool?, mirrored: Bool?, bgMode: String?) {
    videoQueue.async {
      self.stateLock.lock()
      let prevFront = self.isFront
      let prevMirrored = self.isMirrored
      if let f = front { self.isFront = f }
      if let m = mirrored { self.isMirrored = m }
      if let b = bgMode { self.bgMode = b }
      let nextFront = self.isFront
      let nextMirrored = self.isMirrored
      let running = self.isRunning
      self.stateLock.unlock()

      if running && (nextFront != prevFront || nextMirrored != prevMirrored) {
        _ = self.configureSessionLocked(front: nextFront, mirrored: nextMirrored)
      }
    }
  }

  func stop() {
    videoQueue.async {
      if self.session.isRunning {
        self.session.stopRunning()
      }
      self.stateLock.lock()
      self.isRunning = false
      self.stateLock.unlock()

      self.pixelLock.lock()
      self.latestBuffer = nil
      self.pixelLock.unlock()

      DispatchQueue.main.async {
        if self.textureId != -1 {
          self.textureRegistry.unregisterTexture(self.textureId)
          self.textureId = -1
        }
      }
    }
  }

  private func configureSessionLocked(front: Bool, mirrored: Bool) -> Bool {
    session.beginConfiguration()
    defer { session.commitConfiguration() }

    if session.canSetSessionPreset(.iFrame960x540) {
      session.sessionPreset = .iFrame960x540
    } else if session.canSetSessionPreset(.medium) {
      session.sessionPreset = .medium
    }

    for input in session.inputs {
      session.removeInput(input)
    }
    for output in session.outputs {
      session.removeOutput(output)
    }

    let position: AVCaptureDevice.Position = front ? .front : .back
    guard
      let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
      let input = try? AVCaptureDeviceInput(device: device),
      session.canAddInput(input)
    else {
      return false
    }

    if (try? device.lockForConfiguration()) != nil {
      let fps30 = CMTime(value: 1, timescale: 30)
      device.activeVideoMinFrameDuration = fps30
      device.activeVideoMaxFrameDuration = fps30
      device.unlockForConfiguration()
    }
    session.addInput(input)

    let output = AVCaptureVideoDataOutput()
    output.videoSettings = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ]
    output.alwaysDiscardsLateVideoFrames = true
    output.setSampleBufferDelegate(self, queue: videoQueue)
    guard session.canAddOutput(output) else {
      return false
    }
    session.addOutput(output)

    if let conn = output.connection(with: .video) {
      if conn.isVideoOrientationSupported {
        conn.videoOrientation = .portrait
      }
      if conn.isVideoMirroringSupported {
        conn.automaticallyAdjustsVideoMirroring = false
        conn.isVideoMirrored = front && mirrored
      }
    }
    return true
  }

  private func dequeuePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
    if bufferPool == nil || poolWidth != width || poolHeight != height {
      bufferPool = nil
      let attrs: [CFString: Any] = [
        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey: width,
        kCVPixelBufferHeightKey: height,
        kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        kCVPixelBufferMetalCompatibilityKey: true,
      ]
      var pool: CVPixelBufferPool?
      let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
      if status == kCVReturnSuccess {
        bufferPool = pool
        poolWidth = width
        poolHeight = height
      }
    }
    guard let pool = bufferPool else { return nil }
    var outBuffer: CVPixelBuffer?
    let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuffer)
    return status == kCVReturnSuccess ? outBuffer : nil
  }

  func captureOutput(
    _ output: AVCaptureOutput,
    didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard #available(iOS 15.0, *) else { return }
    autoreleasepool {
      guard
        let req = segmentationRequest as? VNGeneratePersonSegmentationRequest,
        let srcBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
      else { return }

      do {
        try sequenceHandler.perform([req], on: srcBuffer)
      } catch {
        return
      }
      guard let maskBuffer = req.results?.first?.pixelBuffer else { return }

      let originalCI = CIImage(cvPixelBuffer: srcBuffer)
      let extent = originalCI.extent
      var maskCI = CIImage(cvPixelBuffer: maskBuffer)
      let scaleX = extent.width / max(maskCI.extent.width, 1.0)
      let scaleY = extent.height / max(maskCI.extent.height, 1.0)
      maskCI = maskCI.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

      stateLock.lock()
      let mode = bgMode
      stateLock.unlock()

      let bgColor: CIColor
      switch mode {
      case "green":
        bgColor = CIColor(red: 0.0, green: 0.85, blue: 0.25, alpha: 1.0)
      case "dark":
        bgColor = CIColor(red: 0.055, green: 0.055, blue: 0.070, alpha: 1.0)
      case "paper":
        bgColor = CIColor(red: 1.0, green: 0.992, blue: 0.961, alpha: 1.0)
      case "yellow":
        bgColor = CIColor(red: 1.0, green: 0.898, blue: 0.0, alpha: 1.0)
      case "mint":
        bgColor = CIColor(red: 0.0, green: 0.898, blue: 0.60, alpha: 1.0)
      default:
        bgColor = CIColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)
      }
      let bgCI = CIImage(color: bgColor).cropped(to: extent)

      guard let blend = CIFilter(name: "CIBlendWithMask") else { return }
      blend.setValue(originalCI, forKey: kCIInputImageKey)
      blend.setValue(bgCI, forKey: kCIInputBackgroundImageKey)
      blend.setValue(maskCI, forKey: kCIInputMaskImageKey)
      guard let outputCI = blend.outputImage else { return }

      let w = Int(extent.width)
      let h = Int(extent.height)
      guard let outBuf = dequeuePixelBuffer(width: w, height: h) else { return }
      ciContext.render(outputCI, to: outBuf, bounds: extent, colorSpace: colorSpace)

      pixelLock.lock()
      latestBuffer = outBuf
      pixelLock.unlock()

      let tid = textureId
      if tid != -1 {
        textureRegistry.textureFrameAvailable(tid)
      }
    }
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    pixelLock.lock()
    defer { pixelLock.unlock() }
    guard let buf = latestBuffer else { return nil }
    return Unmanaged.passRetained(buf)
  }
}

/// Transparent native iOS WKWebView platform view for Live Chat widgets
/// (TikFinity TikTok Live chat overlay, StreamElements, Streamlabs, etc.).
private final class ChatWebViewFactory: NSObject, FlutterPlatformViewFactory {
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    let params = (args as? [String: Any]) ?? [:]
    let urlString = (params["url"] as? String) ?? ""
    return ChatWebViewPlatformView(frame: frame, urlString: urlString)
  }
}

private final class ChatWebViewPlatformView: NSObject, FlutterPlatformView {
  private let webView: WKWebView

  init(frame: CGRect, urlString: String) {
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    let view = WKWebView(frame: frame, configuration: config)
    view.isOpaque = false
    view.backgroundColor = .clear
    view.scrollView.isOpaque = false
    view.scrollView.backgroundColor = .clear
    view.scrollView.bounces = false
    if let url = URL(string: urlString), url.scheme == "https" || url.scheme == "http" {
      view.load(URLRequest(url: url))
    }
    self.webView = view
    super.init()
  }

  func view() -> UIView {
    webView
  }
}
