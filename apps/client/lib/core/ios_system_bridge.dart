import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../src/bridge/generated/api.dart' show DeviceDto;

/// Native iOS system integration for TikTok Live ReplayKit audio mixing (F-24),
/// screen wakelock, and iOS Bonjour (`NetServiceBrowser`) discovery (F-09).
/// Safe no-op on non-iOS platforms and widget tests.
class IosSystemBridge {
  const IosSystemBridge._();

  static const MethodChannel _channel = MethodChannel('ar.remote/system');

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
      if (Platform.isIOS) {
        await _channel.invokeMethod<bool>('setWakelock', enabled);
      }
    } catch (_) {
      // Widget tests or non-iOS platforms.
    }
  }

  /// Native iOS Bonjour browser for `_ar-remote._tcp.` via `mDNSResponder`.
  /// Returns null on non-iOS platforms so callers fall back to Rust `mdns-sd`.
  static Future<List<DeviceDto>?> discoverBonjourHosts({
    int timeoutMs = 2500,
  }) async {
    try {
      if (!Platform.isIOS) return null;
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
