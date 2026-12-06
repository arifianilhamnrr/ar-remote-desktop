import 'dart:async';
import 'dart:convert';
import 'dart:ui' show VoidCallback;

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../src/bridge/generated/api.dart' show TelemetryDto;
import 'ios_system_bridge.dart';

/// Client-side WebRTC Answerer (docs/ARCHITECTURE.md).
///
/// Connects to the authenticated host signaling endpoint
/// (`ws://<ip>:<port>/signal?token=<sessionToken>`), sends `hello`, receives the
/// host's SDP Offer (H.264 video + Opus stereo audio + 3 DataChannels), replies
/// with SDP Answer + trickle ICE candidates, and exposes live telemetry and
/// audio controls.
class WebrtcClient {
  WebrtcClient({
    required this.hostIp,
    this.hostIps = const <String>[],
    required this.port,
    required this.sessionToken,
    this.clientName = 'iPhone',
    this.onStream,
    this.onTelemetry,
    this.onStatusChanged,
    this.onViewportChanged,
  });

  final String hostIp;
  final List<String> hostIps;
  final int port;
  final String sessionToken;
  final String clientName;
  final VoidCallback? onStream;
  final void Function(TelemetryDto telemetry)? onTelemetry;
  final void Function(String status)? onStatusChanged;
  final void Function(double zoom, bool followCursor)? onViewportChanged;

  final RTCVideoRenderer renderer = RTCVideoRenderer();
  RTCPeerConnection? _peer;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  MediaStream? _remoteVideoStream;
  MediaStream? _remoteAudioStream;
  MediaStreamTrack? _remoteAudioTrack;
  Timer? _pingTimer;
  int _lastPingNonce = 0;
  DateTime? _lastPingSentAt;
  int _latestRttMs = 0;
  String? _connectedIp;
  bool _disposed = false;

  bool get hasStream => renderer.srcObject != null;
  bool get hasAudio => _remoteAudioTrack != null;
  int get latestRttMs => _latestRttMs;
  String get activeHostIp => _connectedIp ?? hostIp;
  bool get isUsbConnection => isUsbHostIp(activeHostIp);

  static bool isUsbHostIp(String ip) =>
      ip.startsWith('172.20.10.') ||
      ip.startsWith('192.168.42.') ||
      ip.startsWith('169.254.');

  void _emitStatus(String status) {
    if (!_disposed) {
      onStatusChanged?.call(status);
    }
  }

  Future<void> connect() async {
    try {
      await WebRTC.initialize(options: const <String, dynamic>{
        'zeroPlayoutDelay': true,
        'bypassVoiceProcessing': true,
      });
    } catch (_) {}
    await renderer.initialize();
    await IosSystemBridge.configureReplayKitAudio();

    _emitStatus('CONNECTING SIGNALING...');
    final encodedToken = Uri.encodeQueryComponent(sessionToken);
    final candidates = <String>[
      if (hostIps.isNotEmpty) ...hostIps,
      if (!hostIps.contains(hostIp)) hostIp,
    ];
    Object? lastConnectError;
    for (final candidateIp in candidates) {
      final uri = Uri.parse('ws://$candidateIp:$port/signal?token=$encodedToken');
      final ws = WebSocketChannel.connect(uri);
      try {
        await ws.ready.timeout(const Duration(seconds: 3));
        _channel = ws;
        _connectedIp = candidateIp;
        break;
      } catch (err) {
        lastConnectError = err;
        try {
          await ws.sink.close();
        } catch (_) {}
      }
    }
    if (_channel == null) {
      throw lastConnectError ?? StateError('Tidak dapat terhubung ke signaling host');
    }

    _peer = await createPeerConnection(const <String, dynamic>{
      'iceServers': <Map<String, dynamic>>[],
      'sdpSemantics': 'unified-plan',
    });

    _peer!.onIceCandidate = (candidate) {
      final raw = candidate.candidate;
      if (raw == null || raw.isEmpty) return;
      _sendJson(<String, dynamic>{
        'type': 'ice_candidate',
        'candidate': raw,
        'sdp_mid': candidate.sdpMid,
        'sdp_mline_index': candidate.sdpMLineIndex,
      });
    };

    _peer!.onConnectionState = (state) {
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _emitStatus('LIVE');
          requestKeyframe();
        case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
          _emitStatus('CONNECTING MEDIA...');
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          _emitStatus('DISCONNECTED');
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          _emitStatus('CONNECTION FAILED');
        default:
          break;
      }
    };

    _peer!.onTrack = (event) async {
      if (_disposed) return;
      if (event.track.kind == 'audio') {
        _remoteAudioTrack = event.track;
        _remoteAudioTrack?.enabled = true;
        if (event.streams.isNotEmpty) {
          _remoteAudioStream = event.streams.first;
        }
        onStream?.call();
        return;
      }
      if (event.track.kind == 'video') {
        if (event.streams.isNotEmpty) {
          _remoteVideoStream = event.streams.first;
          renderer.srcObject = _remoteVideoStream;
        } else {
          _remoteVideoStream ??= await createLocalMediaStream('ar-remote-video');
          await _remoteVideoStream!.addTrack(event.track);
          renderer.srcObject = _remoteVideoStream;
        }
        _emitStatus('LIVE');
        onStream?.call();
      }
    };

    _subscription = _channel!.stream.listen(
      _handleSignalingMessage,
      onError: (Object error) => _emitStatus('SIGNAL ERROR: $error'),
      onDone: () => _emitStatus('HOST CLOSED CONNECTION'),
    );

    _emitStatus('REQUESTING OFFER...');
    _sendJson(<String, dynamic>{
      'type': 'hello',
      'device': <String, dynamic>{
        'device_id': 'ios-client',
        'name': clientName,
        'os': 'ios',
        'os_version': 'ios',
        'addresses': <String>[],
        'port': 0,
      },
    });

    _pingTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      _lastPingNonce += 1;
      _lastPingSentAt = DateTime.now();
      _sendJson(<String, dynamic>{
        'type': 'ping',
        'nonce': _lastPingNonce,
      });
    });
  }

  Future<void> _handleSignalingMessage(dynamic raw) async {
    if (_disposed || raw is! String) return;
    try {
      final message = jsonDecode(raw) as Map<String, dynamic>;
      final type = message['type'] as String?;
      switch (type) {
        case 'offer':
          final sdp = message['sdp'] as String?;
          if (sdp == null || _peer == null) return;
          _emitStatus('NEGOTIATING H.264 + OPUS...');
          await _peer!.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
          final answer = await _peer!.createAnswer();
          await _peer!.setLocalDescription(answer);
          _sendJson(<String, dynamic>{
            'type': 'answer',
            'sdp': answer.sdp,
          });
          _emitStatus('ANSWER SENT — WAITING VIDEO...');
        case 'ice_candidate':
          final cand = message['candidate'] as String?;
          if (cand != null && cand.isNotEmpty && _peer != null) {
            await _peer!.addCandidate(RTCIceCandidate(
              cand,
              message['sdp_mid'] as String?,
              message['sdp_mline_index'] as int?,
            ));
          }
        case 'pong':
          final nonce = message['nonce'];
          if (nonce == _lastPingNonce && _lastPingSentAt != null) {
            _latestRttMs = DateTime.now()
                .difference(_lastPingSentAt!)
                .inMilliseconds
                .clamp(0, 9999);
          }
        case 'telemetry':
          final mode = _encoderBadgeFromWire(message['encoder_mode'] as String?);
          final dto = TelemetryDto(
            captureFps: (message['capture_fps'] as num?)?.toDouble() ?? 0,
            encodeFps: (message['encode_fps'] as num?)?.toDouble() ?? 0,
            bitrateKbps: (message['bitrate_kbps'] as num?)?.toInt() ?? 0,
            cpuPercent: (message['cpu_percent'] as num?)?.toDouble() ?? 0,
            rttMs: _latestRttMs,
            encoderBadge: mode,
          );
          onTelemetry?.call(dto);
        case 'viewport_status':
          final zoom = (message['zoom'] as num?)?.toDouble() ?? 1.0;
          final follow = (message['follow_cursor'] as bool?) ?? true;
          onViewportChanged?.call(zoom.clamp(1.0, 4.0), follow);
        case 'error':
          _emitStatus('HOST ERROR: ${message['message'] ?? 'unknown'}');
        default:
          break;
      }
    } catch (error) {
      _emitStatus('PARSE ERROR: $error');
    }
  }

  String _encoderBadgeFromWire(String? raw) => switch (raw) {
        'video_toolbox_hw' => 'ENC: VT-HW',
        'va_api_hw' => 'ENC: VAAPI-HW',
        'nvenc_hw' => 'ENC: NVENC-HW',
        'software_fast' => 'ENC: SW-FAST',
        _ => 'ENC: ?',
      };

  void requestKeyframe() {
    _sendJson(const <String, dynamic>{
      'type': 'control',
      'command': 'request_keyframe',
    });
  }

  void setAudioMuted(bool muted) {
    _remoteAudioTrack?.enabled = !muted;
    _sendJson(<String, dynamic>{
      'type': 'control',
      'command': <String, dynamic>{'mute_audio': muted},
    });
  }

  /// Adjust host encoder bitrate live (`500..=30000` kbps) without reconnecting.
  void setHostBitrate(int kbps) {
    _sendJson(<String, dynamic>{
      'type': 'control',
      'command': <String, dynamic>{'set_bitrate': kbps.clamp(500, 30000)},
    });
  }

  /// Control host-side pre-encode capture Zoom (`1.0..=4.0`) and smooth
  /// Follow-Cursor tracking on the laptop directly from the phone/client.
  void setHostViewport({required double zoom, required bool followCursor}) {
    _sendJson(<String, dynamic>{
      'type': 'control',
      'command': <String, dynamic>{
        'set_viewport': <String, dynamic>{
          'zoom': zoom.clamp(1.0, 4.0),
          'follow_cursor': followCursor,
        },
      },
    });
  }

  Future<void> setAudioVolume(double volume) async {
    final track = _remoteAudioTrack;
    if (track == null) return;
    try {
      await Helper.setVolume(volume.clamp(0.0, 1.0), track);
    } catch (_) {
      // Platform fallback when track volume API is unsupported.
    }
  }

  void _sendJson(Map<String, dynamic> payload) {
    if (_disposed || _channel == null) return;
    try {
      _channel!.sink.add(jsonEncode(payload));
    } catch (_) {}
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pingTimer?.cancel();
    try {
      _channel?.sink.add(jsonEncode(const <String, dynamic>{
        'type': 'control',
        'command': 'disconnect',
      }));
    } catch (_) {}
    await _subscription?.cancel();
    await _channel?.sink.close();
    await _peer?.close();
    await _remoteVideoStream?.dispose();
    await _remoteAudioStream?.dispose();
    await renderer.dispose();
    _peer = null;
    _channel = null;
    _remoteVideoStream = null;
    _remoteAudioStream = null;
    _remoteAudioTrack = null;
  }
}
