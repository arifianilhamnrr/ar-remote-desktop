import 'dart:io' show Directory, Platform;

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../src/bridge/generated/api.dart' show DeviceDto;

class MicGainStatus {
  const MicGainStatus({required this.settable, required this.gain});

  final bool settable;
  final double gain;
}

class MicLevelSample {
  const MicLevelSample({
    required this.level,
    required this.db,
    required this.active,
  });

  final double level;
  final double db;
  final bool active;
}

class SegmentedCameraInfo {
  const SegmentedCameraInfo({
    required this.ok,
    this.textureId,
    this.width = 540,
    this.height = 960,
    this.reason,
  });

  final bool ok;
  final int? textureId;
  final double width;
  final double height;
  final String? reason;
}

/// Cross-platform native system integration (iOS + Android + Desktop fallbacks)
/// for streaming audio setup (F-24), mic VU meter & gain, rear LED flash/torch,
/// on-device AI background removal (Apple Vision / ML Kit), screen wakelock,
/// persistent preset storage, and native LAN mDNS/Bonjour/NSD discovery (F-09).
class IosSystemBridge {
  const IosSystemBridge._();

  static const MethodChannel _channel = MethodChannel('ar.remote/system');
  static bool get _isMobile => Platform.isIOS || Platform.isAndroid;

  static Future<bool> configureReplayKitAudio() async {
    try {
      if (Platform.isIOS) {
        await Helper.setAppleAudioConfiguration(
          AppleAudioConfiguration(
            appleAudioCategory: AppleAudioCategory.playAndRecord,
            appleAudioCategoryOptions: {
              AppleAudioCategoryOption.mixWithOthers,
              AppleAudioCategoryOption.defaultToSpeaker,
              AppleAudioCategoryOption.allowBluetooth,
              AppleAudioCategoryOption.allowBluetoothA2DP,
            },
            appleAudioMode: AppleAudioMode.default_,
          ),
        );
      }
      if (_isMobile) {
        final ok = await _channel.invokeMethod<bool>('configureReplayKitAudio');
        return ok ?? false;
      }
    } catch (_) {
      // Widget tests or unsupported platforms.
    }
    return false;
  }

  static Future<void> setWakelock(bool enabled) async {
    try {
      if (_isMobile) {
        await _channel.invokeMethod<bool>('setWakelock', enabled);
      }
    } catch (_) {
      // Widget tests or desktop platforms.
    }
  }

  static Future<MicGainStatus> getMicGainStatus() async {
    try {
      if (_isMobile) {
        final raw = await _channel.invokeMapMethod<String, dynamic>('getMicGainStatus');
        if (raw != null) {
          return MicGainStatus(
            settable: (raw['settable'] as bool?) ?? false,
            gain: ((raw['gain'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0),
          );
        }
      }
    } catch (_) {}
    return const MicGainStatus(settable: false, gain: 1.0);
  }

  static Future<MicGainStatus> setMicGain(double gain) async {
    final clamped = gain.clamp(0.0, 1.0);
    try {
      if (_isMobile) {
        final raw = await _channel.invokeMapMethod<String, dynamic>('setMicGain', clamped);
        if (raw != null) {
          return MicGainStatus(
            settable: (raw['settable'] as bool?) ?? false,
            gain: ((raw['gain'] as num?)?.toDouble() ?? clamped).clamp(0.0, 1.0),
          );
        }
      }
    } catch (_) {}
    return MicGainStatus(settable: false, gain: clamped);
  }

  static Future<bool> startMicMeter() async {
    try {
      if (_isMobile) {
        return (await _channel.invokeMethod<bool>('startMicMeter')) ?? false;
      }
    } catch (_) {}
    return false;
  }

  static Future<MicLevelSample> getMicLevel() async {
    try {
      if (_isMobile) {
        final raw = await _channel.invokeMapMethod<String, dynamic>('getMicLevel');
        if (raw != null) {
          return MicLevelSample(
            level: ((raw['level'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
            db: (raw['db'] as num?)?.toDouble() ?? -60.0,
            active: (raw['active'] as bool?) ?? false,
          );
        }
      }
    } catch (_) {}
    return const MicLevelSample(level: 0.0, db: -60.0, active: false);
  }

  static Future<void> stopMicMeter() async {
    try {
      if (_isMobile) {
        await _channel.invokeMethod<bool>('stopMicMeter');
      }
    } catch (_) {}
  }

  /// Start native on-device AI person segmentation camera (`FlutterTexture`):
  /// Apple Vision Neural Engine on iOS 15+ and Google ML Kit on Android.
  static Future<SegmentedCameraInfo> startSegmentedCamera({
    required bool front,
    required bool mirrored,
    required String bgMode,
  }) async {
    try {
      if (_isMobile) {
        final raw = await _channel.invokeMapMethod<String, dynamic>(
          'startSegmentedCamera',
          <String, dynamic>{
            'front': front,
            'mirrored': mirrored,
            'bgMode': bgMode,
          },
        );
        if (raw != null) {
          return SegmentedCameraInfo(
            ok: (raw['ok'] as bool?) ?? false,
            textureId: (raw['textureId'] as num?)?.toInt(),
            width: (raw['width'] as num?)?.toDouble() ?? 540,
            height: (raw['height'] as num?)?.toDouble() ?? 960,
            reason: raw['reason'] as String?,
          );
        }
      }
    } catch (e) {
      return SegmentedCameraInfo(ok: false, reason: '$e');
    }
    return const SegmentedCameraInfo(
      ok: false,
      reason: 'Remove Background native tersedia di iOS 15+ & Android.',
    );
  }

  static Future<void> updateSegmentedCamera({
    bool? front,
    bool? mirrored,
    String? bgMode,
  }) async {
    try {
      if (_isMobile) {
        await _channel.invokeMethod<bool>(
          'updateSegmentedCamera',
          <String, dynamic>{
            'front': ?front,
            'mirrored': ?mirrored,
            'bgMode': ?bgMode,
          },
        );
      }
    } catch (_) {}
  }

  static Future<void> stopSegmentedCamera() async {
    try {
      if (_isMobile) {
        await _channel.invokeMethod<bool>('stopSegmentedCamera');
      }
    } catch (_) {}
  }

  /// Control the physical rear LED torch on iOS & Android with brightness `level` (0.05..1.0).
  static Future<bool> setCameraTorch({
    required bool enabled,
    double level = 0.85,
  }) async {
    try {
      if (_isMobile) {
        final raw = await _channel.invokeMapMethod<String, dynamic>(
          'setCameraTorch',
          <String, dynamic>{'enabled': enabled, 'level': level.clamp(0.05, 1.0)},
        );
        return (raw?['ok'] as bool?) ?? false;
      }
    } catch (_) {}
    return false;
  }

  /// Platform-appropriate writable directory for saving Studio Presets JSON.
  static Future<Directory> getSupportDirectory() async {
    try {
      if (_isMobile) {
        final path = await _channel.invokeMethod<String>('getSupportDir');
        if (path != null && path.isNotEmpty) {
          final dir = Directory(path);
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
          return dir;
        }
      }
      final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
      if (home != null && home.isNotEmpty) {
        final dir = Directory('$home/.ar-remote-desktop');
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        return dir;
      }
    } catch (_) {}
    return Directory.systemTemp;
  }

  /// Native mobile Bonjour/NSD browser for `_ar-remote._tcp.` (iOS `NetServiceBrowser`
  /// and Android `NsdManager`). Returns `null` on desktop so Rust `mdns-sd` runs.
  static Future<List<DeviceDto>?> discoverBonjourHosts({
    int timeoutMs = 2500,
  }) async {
    try {
      if (!_isMobile) return null;
      final raw = await _channel.invokeListMethod<dynamic>(
        'discoverBonjourHosts',
        timeoutMs,
      );
      if (raw == null) return const [];
      final devices = <DeviceDto>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final rawAddrs = (map['addresses'] as List<dynamic>? ?? const [])
            .map((e) => '$e')
            .toList();
        if (rawAddrs.isEmpty) continue;
        devices.add(DeviceDto(
          deviceId: '${map['device_id'] ?? map['name'] ?? 'host'}',
          name: '${map['name'] ?? 'AR Host'}',
          osBadge: '${map['os_badge'] ?? 'MACOS'}',
          addresses: rawAddrs,
          port: (map['port'] as num?)?.toInt() ?? 7878,
          paired: false,
          rttMs: null,
        ));
      }
      return devices;
    } catch (_) {
      return null;
    }
  }
}
