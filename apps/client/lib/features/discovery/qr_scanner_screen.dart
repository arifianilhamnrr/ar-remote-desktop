import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../theme/brutal_tokens.dart';
import '../../theme/brutal_widgets.dart';

/// Kamera QR scanner untuk PAIR URI. Hasil dikembalikan ke DiscoveryScreen.
class QrScannerScreen extends StatefulWidget {
  const QrScannerScreen({super.key});

  @override
  State<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends State<QrScannerScreen> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  bool _handled = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: BrutalColors.stage,
      appBar: AppBar(
        title: Text('SCAN PAIR QR', style: Theme.of(context).textTheme.titleLarge),
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: (capture) {
              if (_handled) return;
              for (final barcode in capture.barcodes) {
                final value = barcode.rawValue;
                if (value != null && value.startsWith('arremote://pair')) {
                  _handled = true;
                  Navigator.of(context).pop<String>(value);
                  return;
                }
              }
            },
          ),
          IgnorePointer(
            child: Center(
              child: Container(
                width: 260,
                height: 260,
                decoration: BoxDecoration(
                  color: Colors.transparent,
                  border: Border.all(color: BrutalColors.yellow, width: 5),
                  borderRadius: const BorderRadius.all(BrutalTokens.radiusCard),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 24,
            left: 24,
            right: 24,
            child: SafeArea(
              top: false,
              child: BrutalBadge(
                label: 'ARAHKAN KE QR CODE DI LAPTOP',
                color: BrutalColors.yellow,
                small: true,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
