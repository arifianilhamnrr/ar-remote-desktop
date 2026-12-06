import 'package:flutter/material.dart';

import '../../core/rust_bridge.dart';
import '../../src/bridge/generated/api.dart' show HealthReportDto;
import '../../theme/brutal_tokens.dart';
import '../../theme/brutal_widgets.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.health});

  final HealthReportDto health;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final bool _roundTripOk;

  @override
  void initState() {
    super.initState();
    _roundTripOk = RustBridge.protocolRoundTripOk();
  }

  @override
  Widget build(BuildContext context) {
    final health = widget.health;
    return Scaffold(
      appBar: AppBar(
        title: Text('Settings', style: Theme.of(context).textTheme.titleLarge),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1),
        ),
      ),
      body: RepaintBoundary(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Core Runtime',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              BrutalCard(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _row(context, 'Version', 'v${health.version}'),
                    const Divider(height: 1),
                    _row(context, 'Protocol', 'v${health.protocolVersion}'),
                    const Divider(height: 1),
                    _row(context, 'Target OS', health.targetOs),
                    const Divider(height: 1),
                    _row(
                      context,
                      'Typography',
                      BrutalTokens.typographyLabel,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Text('Diagnostics',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              BrutalCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Protocol Round-Trip',
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    color: BrutalColors.ink,
                                  ),
                        ),
                        BrutalBadge(
                          label: _roundTripOk ? 'Passed' : 'Failed',
                          icon:
                              _roundTripOk ? Icons.check : Icons.error_outline,
                          color: _roundTripOk
                              ? BrutalColors.mintSoft
                              : BrutalColors.dangerSoft,
                          textColor: _roundTripOk
                              ? BrutalColors.mintInk
                              : BrutalColors.dangerInk,
                          small: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    BrutalButton(
                      label: 'Run Loopback Test',
                      icon: Icons.play_arrow_outlined,
                      small: true,
                      expanded: true,
                      variant: BrutalVariant.ghost,
                      onPressed: () {
                        final t = RustBridge.loopbackSelfTest();
                        showDialog<void>(
                          context: context,
                          builder: (context) => AlertDialog(
                            backgroundColor: BrutalColors.white,
                            title: Text('Loopback Test',
                                style: Theme.of(context).textTheme.titleLarge),
                            content: Text(
                              'FPS ${t.captureFps.toStringAsFixed(0)} · RTT ${t.rttMs} ms\n'
                              'Encoder ${t.encoderBadge}\n'
                              'In-process check only.',
                              style: BrutalTokens.mono.copyWith(fontSize: 12.5),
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
      ),
    );
  }

  Widget _row(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: BrutalColors.ink),
          ),
          Text(
            value,
            style: BrutalTokens.mono.copyWith(
              fontSize: 12,
              color: BrutalColors.inkMuted,
            ),
          ),
        ],
      ),
    );
  }
}
