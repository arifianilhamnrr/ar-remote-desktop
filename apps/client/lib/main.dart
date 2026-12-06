import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'core/rust_bridge.dart';
import 'features/discovery/discovery_screen.dart';
import 'theme/brutal_tokens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Enable zero-ms WebRTC video playout delay (WebRTC-ForcePlayoutDelay/min_ms:0,max_ms:0/)
  // and bypass voice-processing DSP before any PeerConnection is constructed.
  try {
    await WebRTC.initialize(options: const <String, dynamic>{
      'zeroPlayoutDelay': true,
      'bypassVoiceProcessing': true,
    });
  } catch (_) {
    // Platform or test environment without native WebRTC plugin.
  }
  await RustBridge.init();
  runApp(const ArApp());
}

class ArApp extends StatelessWidget {
  const ArApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AR Remote Desktop',
      debugShowCheckedModeBanner: false,
      theme: BrutalTheme.light,
      home: DiscoveryScreen(health: RustBridge.healthCheck()),
    );
  }
}
