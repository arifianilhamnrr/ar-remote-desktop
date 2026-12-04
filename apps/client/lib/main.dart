import 'package:flutter/material.dart';

import 'core/rust_bridge.dart';
import 'features/discovery/discovery_screen.dart';
import 'theme/brutal_tokens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
