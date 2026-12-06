import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ar_client/features/discovery/discovery_screen.dart';
import 'package:ar_client/features/stage/stage_screen.dart';
import 'package:ar_client/src/bridge/generated/api.dart';
import 'package:ar_client/theme/brutal_tokens.dart';

HealthReportDto fakeHealth() => HealthReportDto(
      ok: true,
      version: '0.2.0',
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

    expect(find.text('AR Remote'), findsOneWidget);
    expect(find.text('SCAN QR'), findsOneWidget);
    expect(find.text('Perangkat Lokal'), findsOneWidget);
    expect(find.text('MANUAL IP'), findsOneWidget);
    expect(find.text('PREVIEW STUDIO OFFLINE'), findsOneWidget);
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
    await tester.ensureVisible(find.text('FLASH'));
    await tester.pumpAndSettle();
    expect(find.text('FLASH'), findsOneWidget);
    expect(find.text('FACECAM STUDIO PREVIEW'), findsOneWidget);
    expect(find.textContaining('ENC: SW-FAST'), findsOneWidget);

    // Open Screen Mirror studio sheet and verify layout, rotation & size controls
    await tester.ensureVisible(find.text('SCREEN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SCREEN'));
    await tester.pumpAndSettle();
    expect(find.text('SCREEN MIRROR'), findsOneWidget);
    expect(find.text('HOST ZOOM (FOLLOW CURSOR)'), findsOneWidget);
    expect(find.text('FOLLOW: ON'), findsOneWidget);
    expect(find.text('BITRATE STREAM (LIVE)'), findsOneWidget);
    expect(find.text('20M'), findsOneWidget);
    expect(find.text('GAME ATAS'), findsOneWidget);
    expect(find.text('CAM ATAS'), findsOneWidget);
    expect(find.text('ROTASI SCREEN'), findsOneWidget);
    expect(find.text('ORIENTASI LAYAR HP'), findsOneWidget);
    expect(find.text('TOP HALF 9:16'), findsOneWidget);
    expect(find.text('SCREEN SIZE / ZOOM'), findsOneWidget);
    await tester.ensureVisible(find.text('DONE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();

    // Open Cam Studio sheet: verify AI BG removal, floating sliders & Split layout
    await tester.ensureVisible(find.text('CAM STUDIO'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CAM STUDIO'));
    await tester.pumpAndSettle();
    expect(find.text('REMOVE BACKGROUND (AI)'), findsOneWidget);
    expect(find.text('CUTOUT'), findsOneWidget);
    expect(find.text('ROTASI WEBCAM'), findsOneWidget);
    expect(find.text('WEBCAM SIZE'), findsOneWidget);
    expect(find.text('KIRI ATAS'), findsOneWidget);
    await tester.ensureVisible(find.text('GAME ATAS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('GAME ATAS'));
    await tester.pumpAndSettle();
    expect(find.text('RASIO SPLIT'), findsOneWidget);
    expect(find.text('WEBCAM ZOOM'), findsOneWidget);
    expect(find.text('WEBCAM SPLIT PANE (OFF)'), findsOneWidget);
    await tester.ensureVisible(find.text('DONE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();

    // Open Live Chat studio sheet and test Neobrutalism chat overlay
    await tester.tap(find.text('CHAT'));
    await tester.pumpAndSettle();
    expect(find.text('LIVE CHAT OVERLAY'), findsOneWidget);
    await tester.tap(find.text('+ TEST CHAT'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('DONE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();
    expect(find.textContaining('budi_gaming'), findsOneWidget);

    // Open Audio Mixer sheet and verify real-time mic VU meter widget
    await tester.tap(find.text('AUDIO'));
    await tester.pumpAndSettle();
    expect(find.text('MIC LEVEL REAL-TIME'), findsOneWidget);
    await tester.ensureVisible(find.text('DONE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('CLEAN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CLEAN'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ENC: SW-FAST'), findsNothing);
    expect(find.text('FACECAM STUDIO PREVIEW'), findsOneWidget);
  });
}
