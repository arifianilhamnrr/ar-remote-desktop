import 'package:ar_client/features/remote/remote_control_kit.dart';
import 'package:ar_client/features/stage/stage_screen.dart';
import 'package:ar_client/src/bridge/generated/api.dart' show TelemetryDto;
import 'package:ar_client/theme/brutal_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _SpyInputSink implements RemoteInputSink {
  final List<String> log = <String>[];

  @override
  void sendMouseMoveAbs(double x, double y) =>
      log.add('abs:${x.toStringAsFixed(2)},${y.toStringAsFixed(2)}');

  @override
  void sendMouseMoveRel(double dx, double dy) =>
      log.add('rel:${dx.toStringAsFixed(3)},${dy.toStringAsFixed(3)}');

  @override
  void sendMouseButton(String button, {required bool down}) =>
      log.add('btn:$button:${down ? 'down' : 'up'}');

  @override
  void sendMouseClick(String button) => log.add('click:$button');

  @override
  void sendDoubleClick() => log.add('dblclick');

  @override
  void sendMouseScroll(int dx, int dy) => log.add('scroll:$dx,$dy');

  @override
  void sendKeyTap(
    int hidKeycode, {
    bool ctrl = false,
    bool shift = false,
    bool alt = false,
    bool meta = false,
  }) =>
      log.add('key:$hidKeycode:c=$ctrl,s=$shift,a=$alt,m=$meta');

  @override
  void sendText(String text) => log.add('text:$text');

  @override
  void sendShortcut(String shortcut) => log.add('shortcut:$shortcut');
}

void main() {
  test('mapScreenTapToNormalized handles FIT letterboxing, FILL, and rotation', () {
    // 16:9 video inside 400x400 square pane with FIT -> video height is 225, top=87.5..312.5
    final center = mapScreenTapToNormalized(
      localPosition: const Offset(200, 200),
      paneSize: const Size(400, 400),
      videoSize: const Size(1280, 720),
      cover: false,
      screenScale: 1.0,
      screenOffsetX: 0.0,
      screenOffsetY: 0.0,
      quarterTurns: 0,
    );
    expect(center.dx, closeTo(0.5, 0.001));
    expect(center.dy, closeTo(0.5, 0.001));

    final topLeftOfVideo = mapScreenTapToNormalized(
      localPosition: const Offset(0, 87.5),
      paneSize: const Size(400, 400),
      videoSize: const Size(1280, 720),
      cover: false,
      screenScale: 1.0,
      screenOffsetX: 0.0,
      screenOffsetY: 0.0,
      quarterTurns: 0,
    );
    expect(topLeftOfVideo.dx, closeTo(0.0, 0.001));
    expect(topLeftOfVideo.dy, closeTo(0.0, 0.001));

    // 90° clockwise rotation inside 400x800 pane (center is 200, 400):
    final rotated = mapScreenTapToNormalized(
      localPosition: const Offset(200, 400),
      paneSize: const Size(400, 800),
      videoSize: const Size(1280, 720),
      cover: false,
      screenScale: 1.0,
      screenOffsetX: 0.0,
      screenOffsetY: 0.0,
      quarterTurns: 1,
    );
    expect(rotated.dx, closeTo(0.5, 0.001));
    expect(rotated.dy, closeTo(0.5, 0.001));

    // Top-right corner (400, 0) rotated 90° CW corresponds to top-left (0, 0) of video
    final rotatedTopLeft = mapScreenTapToNormalized(
      localPosition: const Offset(400, 0),
      paneSize: const Size(400, 800),
      videoSize: const Size(1280, 720),
      cover: false,
      screenScale: 1.0,
      screenOffsetX: 0.0,
      screenOffsetY: 0.0,
      quarterTurns: 1,
    );
    expect(rotatedTopLeft.dx, closeTo(0.0, 0.001));
    expect(rotatedTopLeft.dy, closeTo(0.0, 0.001));
  });

  test('asciiCharToHidKeycode maps letters and digits accurately', () {
    expect(asciiCharToHidKeycode('a'), 0x04);
    expect(asciiCharToHidKeycode('Z'), 0x1D);
    expect(asciiCharToHidKeycode('1'), 0x1E);
    expect(asciiCharToHidKeycode('0'), 0x27);
    expect(asciiCharToHidKeycode(' '), 0x2C);
  });

  testWidgets('StageScreen remote mode dispatches virtual mouse, trackpad, keyboard, and quick keys',
      (tester) async {
    final spy = _SpyInputSink();
    await tester.pumpWidget(
      MaterialApp(
        theme: BrutalTheme.light,
        home: StageScreen(
          enableLiveCamera: false,
          debugInputSink: spy,
          telemetry: const TelemetryDto(
            captureFps: 60,
            encodeFps: 60,
            bitrateKbps: 6000,
            cpuPercent: 8,
            rttMs: 4,
            encoderBadge: 'ENC: VT-HW',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // In STREAM LOCK (default), tapping stage center must NOT emit remote input (F-27).
    await tester.tapAt(const Offset(200, 200));
    await tester.pump();
    expect(spy.log, isEmpty);

    // Switch to REMOTE MODE -> Virtual Mouse & Remote Control Dock appears!
    await tester.tap(find.text('REMOTE MODE'));
    await tester.pumpAndSettle();
    expect(find.text('L-CLICK'), findsOneWidget);
    expect(find.text('R-CLICK'), findsOneWidget);
    expect(find.text('PAD'), findsOneWidget);
    expect(find.text('KEYB'), findsOneWidget);
    expect(find.text('KEYS'), findsOneWidget);

    // Test Virtual Mouse clicks & Drag lock
    await tester.tap(find.text('L-CLICK'));
    await tester.tap(find.text('R-CLICK'));
    await tester.tap(find.text('DRAG'));
    await tester.pump();
    expect(spy.log, contains('click:left'));
    expect(spy.log, contains('click:right'));
    expect(spy.log, contains('btn:left:down'));

    // Open OS Quick Keys and send ESC + COPY
    await tester.tap(find.text('KEYS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ESC'));
    await tester.tap(find.text('COPY'));
    await tester.pump();
    expect(spy.log, contains('shortcut:escape'));
    expect(spy.log, contains('shortcut:copy'));

    // Open Virtual Trackpad drawer
    await tester.tap(find.text('PAD'));
    await tester.pumpAndSettle();
    expect(find.text('VIRTUAL TRACKPAD & MOUSE'), findsOneWidget);

    // Open Virtual Keyboard and verify text + Backspace
    await tester.tap(find.text('KEYB'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('⌫'));
    await tester.tap(find.text('↵'));
    await tester.pump();
    expect(spy.log, contains('shortcut:backspace'));
    expect(spy.log, contains('shortcut:enter'));
    await tester.tap(find.text('✕'));
    await tester.pumpAndSettle();

    // Exit REMOTE MODE via LOCK -> automatically releases held DRAG button!
    await tester.tap(find.text('LOCK'));
    await tester.pumpAndSettle();
    expect(spy.log.last, 'btn:left:up');
    expect(find.text('STREAM LOCK'), findsOneWidget);
  });
}
