import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Native iOS system integration for TikTok Live ReplayKit audio mixing (F-24)
/// and screen wakelock. Safe no-op on non-iOS platforms and widget tests.
class IosSystemBridge {
  const IosSystemBridge._();

  static const MethodChannel _channel = MethodChannel('ar.remote/system');

  static Future<bool> configureReplayKitAudio() async {
    try {
      if (Platform.isIOS) {
        // Tell flutter_webrtc's internal RTCAudioSession NOT to switch to
        // voiceChat earpiece mode when remote audio starts playing.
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
}
