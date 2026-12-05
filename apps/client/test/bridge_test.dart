import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ar_client/features/discovery/discovery_screen.dart';
import 'package:ar_client/features/stage/stage_screen.dart';
import 'package:ar_client/src/bridge/generated/api.dart';
import 'package:ar_client/theme/brutal_tokens.dart';

HealthReportDto fakeHealth() => HealthReportDto(
      ok: true,
      version: '0.1.0',
      protocolVersion: 1,
      targetOs: 'macos',
      defaultConfig: const SessionConfigDto(
        width: 1280,
        height: 720,
        fps: 30,
        videoBitrateKbps: 4500,
        audioBitrateKbps: 96,
        audioFrameMs: 20,
        preferHwEncoder: true,
        monitorIndex: 0,
      ),
    );

TelemetryDto fakeTelemetry() => const TelemetryDto(
      captureFps: 30,
      encodeFps: 30,
      bitrateKbps: 3500,
      cpuPercent: 12,
      rttMs: 18,
      encoderBadge: 'ENC: SW-FAST',
    );

void main() {
  testWidgets('discovery screen renders Neobrutalism radar & QR CTA',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: BrutalTheme.light,
      home: DiscoveryScreen(
        health: fakeHealth(),
        loopback: fakeTelemetry(),
        protocolOk: true,
        autoDiscover: false,
      ),
    ));

    expect(find.text('AR // REMOTE'), findsOneWidget);
    expect(find.text('⊞ SCAN QR CODE'), findsOneWidget);
    expect(find.text('LAPTOP DI WI-FI LOKAL'), findsOneWidget);
    expect(find.text('+ MANUAL IP'), findsOneWidget);
    expect(find.text('TEST FACECAM STUDIO (OFFLINE)'), findsOneWidget);
  });

  testWidgets('stage defaults to stream lock and hides HUD in clean feed mode',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: BrutalTheme.light,
      home: StageScreen(
        telemetry: fakeTelemetry(),
        enableLiveCamera: false,
      ),
    ));

    expect(find.textContaining('STREAM LOCK'), findsOneWidget);
    expect(find.text('SCREEN'), findsOneWidget);
    expect(find.text('CAM ON'), findsOneWidget);
    expect(find.text('PRESETS'), findsOneWidget);
    expect(find.text('FLASH'), findsOneWidget);
    expect(find.text('FACECAM STUDIO PREVIEW'), findsOneWidget);
    expect(find.textContaining('ENC: SW-FAST'), findsOneWidget);

    // Open Screen Mirror studio sheet and verify size/position controls
    await tester.tap(find.text('SCREEN'));
    await tester.pumpAndSettle();
    expect(find.text('SCREEN MIRROR'), findsOneWidget);
    expect(find.text('TOP HALF 9:16'), findsOneWidget);
    expect(find.text('SCREEN SIZE / ZOOM'), findsOneWidget);
    await tester.ensureVisible(find.text('DONE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();

    // Open Cam Studio sheet and verify webcam size/position sliders & corner snaps
    await tester.tap(find.text('CAM STUDIO'));
    await tester.pumpAndSettle();
    expect(find.text('WEBCAM SIZE'), findsOneWidget);
    expect(find.text('↖ KIRI ATAS'), findsOneWidget);
    await tester.ensureVisible(find.text('DONE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();

    // Open Audio Mixer sheet and verify real-time mic VU meter widget
    await tester.tap(find.text('AUDIO'));
    await tester.pumpAndSettle();
    expect(find.text('MIC LEVEL REAL-TIME'), findsOneWidget);
    await tester.ensureVisible(find.text('DONE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('CLEAN'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ENC: SW-FAST'), findsNothing);
    expect(find.text('FACECAM STUDIO PREVIEW'), findsOneWidget);
  });
}
