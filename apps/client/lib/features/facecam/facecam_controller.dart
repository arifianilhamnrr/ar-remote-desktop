import 'dart:io' show Platform;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/ios_system_bridge.dart';
import 'facecam_shapes.dart';

/// Live iPhone/multi-platform Facecam controller (F-15, F-18).
///
/// Enforces `<= 720p @ 30fps` and `audio: false` per `docs/GUIDELINES.md` so
/// the camera preview stays cool/battery-friendly and NEVER steals or conflicts
/// with the iOS microphone / ReplayKit AudioSession during TikTok Live.
/// Supports rear LED flash/torch and on-device Apple Vision background removal.
class FacecamController {
  final RTCVideoRenderer renderer = RTCVideoRenderer();
  MediaStream? _stream;
  bool _initialized = false;
  bool _active = false;
  bool _frontCamera = true;
  bool _mirrored = true;
  bool _torchOn = false;
  double _torchLevel = 0.85;
  FacecamBgMode _bgMode = FacecamBgMode.off;
  int? _segmentedTextureId;
  Size _segmentedSize = const Size(540, 960);
  String? _error;

  bool get usesSegmentedTexture =>
      _bgMode != FacecamBgMode.off && _segmentedTextureId != null;
  int? get segmentedTextureId => _segmentedTextureId;
  Size get segmentedSize => _segmentedSize;
  FacecamBgMode get bgMode => _bgMode;
  bool get isActive =>
      _active && (usesSegmentedTexture || renderer.srcObject != null);
  bool get isFrontCamera => _frontCamera;
  bool get isMirrored => _mirrored;
  bool get isTorchOn => _torchOn;
  double get torchLevel => _torchLevel;
  String? get error => _error;

  void configurePreferences({
    required bool frontCamera,
    required bool mirrored,
    double? torchLevel,
    FacecamBgMode? bgMode,
  }) {
    _frontCamera = frontCamera;
    _mirrored = mirrored;
    if (torchLevel != null) {
      _torchLevel = torchLevel.clamp(0.05, 1.0);
    }
    if (bgMode != null) {
      _bgMode = bgMode;
    }
  }

  Future<void> start() async {
    if (_active) return;
    _error = null;

    if (_bgMode != FacecamBgMode.off && (Platform.isIOS || Platform.isAndroid)) {
      final info = await IosSystemBridge.startSegmentedCamera(
        front: _frontCamera,
        mirrored: _mirrored,
        bgMode: _bgMode.name,
      );
      if (info.ok && info.textureId != null) {
        _segmentedTextureId = info.textureId;
        _segmentedSize = Size(info.width, info.height);
        _active = true;
        if (_torchOn && !_frontCamera) {
          await setTorch(true, level: _torchLevel);
        }
        return;
      }
      _error = info.reason;
      // Fallback cleanly to standard WebRTC camera if segmentation unavailable.
    }

    try {
      if (!_initialized) {
        await renderer.initialize();
        _initialized = true;
      }
      final stream = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': false,
        'video': <String, dynamic>{
          'facingMode': _frontCamera ? 'user' : 'environment',
          'width': const <String, dynamic>{'ideal': 1280},
          'height': const <String, dynamic>{'ideal': 720},
          'frameRate': const <String, dynamic>{'ideal': 30, 'max': 30},
        },
      });
      _stream = stream;
      renderer.srcObject = stream;
      _active = true;
      if (_torchOn && !_frontCamera) {
        await setTorch(true, level: _torchLevel);
      }
    } catch (err) {
      _error = '$err';
      _active = false;
      debugPrint('[FacecamController] start failed: $err');
    }
  }

  Future<void> stop() async {
    if (_torchOn) {
      await setTorch(false);
    }
    _active = false;
    if (_segmentedTextureId != null) {
      _segmentedTextureId = null;
      await IosSystemBridge.stopSegmentedCamera();
    }
    final stream = _stream;
    _stream = null;
    if (_initialized) {
      renderer.srcObject = null;
    }
    if (stream != null) {
      for (final track in stream.getTracks()) {
        await track.stop();
      }
      await stream.dispose();
    }
  }

  /// Switch background removal mode (`off` <-> `transparent`/`green`/etc.).
  /// Changing between active BG modes updates the live Metal filter with 0ms restart.
  Future<void> setBackgroundMode(FacecamBgMode mode) async {
    final prev = _bgMode;
    _bgMode = mode;
    if (!_active) return;

    if (prev != FacecamBgMode.off &&
        mode != FacecamBgMode.off &&
        _segmentedTextureId != null) {
      await IosSystemBridge.updateSegmentedCamera(
        front: _frontCamera,
        mirrored: _mirrored,
        bgMode: mode.name,
      );
      return;
    }

    // Switching between standard WebRTC camera and native Apple Vision camera:
    // release the old AVCaptureSession before starting the new one.
    final keepTorch = _torchOn && !_frontCamera;
    await stop();
    if (keepTorch) _torchOn = true;
    await start();
  }

  Future<void> switchCamera({bool? toFront}) async {
    final targetFront = toFront ?? !_frontCamera;
    if (targetFront == _frontCamera && _active) return;

    // Always turn off rear LED torch before switching to front camera.
    if (targetFront && _torchOn) {
      await setTorch(false);
    }

    if (usesSegmentedTexture) {
      _frontCamera = targetFront;
      _mirrored = targetFront;
      await IosSystemBridge.updateSegmentedCamera(
        front: _frontCamera,
        mirrored: _mirrored,
      );
      return;
    }

    final videoTracks = _stream?.getVideoTracks() ?? const [];
    if (videoTracks.isEmpty) {
      _frontCamera = targetFront;
      _mirrored = targetFront;
      return;
    }
    try {
      await Helper.switchCamera(videoTracks.first);
      _frontCamera = targetFront;
      _mirrored = targetFront;
    } catch (err) {
      debugPrint('[FacecamController] switchCamera failed: $err');
    }
  }

  /// Control rear LED flash/torch. Returns `false` if unavailable (e.g. front camera).
  Future<bool> setTorch(bool enabled, {double? level}) async {
    if (level != null) {
      _torchLevel = level.clamp(0.05, 1.0);
    }
    if (enabled && _frontCamera) {
      _torchOn = false;
      return false;
    }
    // Try native iOS AVCaptureDevice torch first (supports smooth brightness level).
    var ok = await IosSystemBridge.setCameraTorch(
      enabled: enabled,
      level: _torchLevel,
    );
    // Fallback to flutter_webrtc track torch (Android / cross-platform).
    if (!ok) {
      final videoTracks = _stream?.getVideoTracks() ?? const [];
      if (videoTracks.isNotEmpty) {
        try {
          await videoTracks.first.setTorch(enabled);
          ok = true;
        } catch (err) {
          debugPrint('[FacecamController] track.setTorch failed: $err');
        }
      }
    }
    _torchOn = ok && enabled;
    return ok;
  }

  void toggleMirror() {
    _mirrored = !_mirrored;
    if (usesSegmentedTexture) {
      IosSystemBridge.updateSegmentedCamera(
        front: _frontCamera,
        mirrored: _mirrored,
      );
    }
  }

  Future<void> dispose() async {
    await stop();
    if (_initialized) {
      await renderer.dispose();
      _initialized = false;
    }
  }
}
