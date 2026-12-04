import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Live iPhone/multi-platform Facecam controller (F-15, F-18).
///
/// Enforces `720p @ 30fps` and `audio: false` per `docs/GUIDELINES.md` so the
/// camera preview stays cool/battery-friendly and NEVER steals or conflicts
/// with the iOS microphone / ReplayKit AudioSession during TikTok Live.
class FacecamController {
  final RTCVideoRenderer renderer = RTCVideoRenderer();
  MediaStream? _stream;
  bool _initialized = false;
  bool _active = false;
  bool _frontCamera = true;
  bool _mirrored = true;
  String? _error;

  bool get isActive => _active && renderer.srcObject != null;
  bool get isFrontCamera => _frontCamera;
  bool get isMirrored => _mirrored;
  String? get error => _error;

  Future<void> start() async {
    if (_active) return;
    _error = null;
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
    } catch (err) {
      _error = '$err';
      _active = false;
      debugPrint('[FacecamController] start failed: $err');
    }
  }

  Future<void> stop() async {
    _active = false;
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

  Future<void> switchCamera() async {
    final videoTracks = _stream?.getVideoTracks() ?? const [];
    if (videoTracks.isEmpty) {
      _frontCamera = !_frontCamera;
      return;
    }
    try {
      await Helper.switchCamera(videoTracks.first);
      _frontCamera = !_frontCamera;
      _mirrored = _frontCamera;
    } catch (err) {
      debugPrint('[FacecamController] switchCamera failed: $err');
    }
  }

  void toggleMirror() {
    _mirrored = !_mirrored;
  }

  Future<void> dispose() async {
    await stop();
    if (_initialized) {
      await renderer.dispose();
      _initialized = false;
    }
  }
}
