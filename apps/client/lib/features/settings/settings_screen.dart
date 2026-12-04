import 'package:flutter/material.dart';

import '../../core/rust_bridge.dart';
import '../../src/bridge/generated/api.dart' show HealthReportDto;
import '../../theme/brutal_tokens.dart';
import '../../theme/brutal_widgets.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.health});

  final HealthReportDto health;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('SETTINGS', style: Theme.of(context).textTheme.titleLarge)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BrutalCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('RUST CORE', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  _row(context, 'VERSION', 'v${health.version}'),
                  _row(context, 'PROTOCOL', 'v${health.protocolVersion}'),
                  _row(context, 'TARGET OS', health.targetOs),
                  _row(
                    context,
                    'FONT',
                    '${BrutalTokens.bodyFont} + ${BrutalTokens.monoFont}',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            BrutalCard(
              color: BrutalColors.paperAlt,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('VALIDATION', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  BrutalBadge(
                    label: RustBridge.protocolRoundTripOk()
                        ? 'PROTOCOL ROUND-TRIP OK'
                        : 'PROTOCOL ROUND-TRIP FAIL',
                    color: RustBridge.protocolRoundTripOk()
                        ? BrutalColors.mint
                        : BrutalColors.danger,
                  ),
                  const SizedBox(height: 12),
                  BrutalButton(
                    label: 'RUN LOOPBACK TEST',
                    small: true,
                    expanded: true,
                    variant: BrutalVariant.blue,
                    onPressed: () {
                      final t = RustBridge.loopbackSelfTest();
                      showDialog<void>(
                        context: context,
                        builder: (context) => AlertDialog(
                          backgroundColor: BrutalColors.paper,
                          title: Text('LOOPBACK', style: Theme.of(context).textTheme.titleLarge),
                          content: Text(
                            'FPS ${t.captureFps.toStringAsFixed(0)} • RTT ${t.rttMs} ms\n'
                            'Encoder ${t.encoderBadge}\n'
                            'In-process test: jaringan & GPU belum diuji.',
                            style: BrutalTokens.mono,
                          ),
                          actions: [
                            BrutalButton(
                              label: 'OK',
                              small: true,
                              onPressed: () => Navigator.pop(context),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyMedium),
          Text(value, style: BrutalTokens.mono.copyWith(fontSize: 12)),
        ],
      ),
    );
  }
}
