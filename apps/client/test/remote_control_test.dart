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

  test('computeLiveTextDiff handles typing, backspace, autocorrect, and emojis', () {
    final add = computeLiveTextDiff(' hal', ' halo');
    expect(add.backspaces, 0);
    expect(add.inserted, 'o');

    final del = computeLiveTextDiff(' halo', ' hal');
    expect(del.backspaces, 1);
    expect(del.inserted, '');

    final autocorrect = computeLiveTextDiff(' teh', ' the');
    expect(autocorrect.backspaces, 2);
    expect(autocorrect.inserted, 'he');

    final emoji = computeLiveTextDiff(' ok😀', ' ok');
    expect(emoji.backspaces, 1);
    expect(emoji.inserted, '');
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

    // Test Virtual Mouse clicks, Drag lock, and direct Zoom In/Out buttons in dock
    await tester.tap(find.text('L-CLICK'));
    await tester.tap(find.text('R-CLICK'));
    await tester.tap(find.text('DRAG'));
    await tester.pump();
    expect(spy.log, contains('click:left'));
    expect(spy.log, contains('click:right'));
    expect(spy.log, contains('btn:left:down'));

    await tester.ensureVisible(find.text('ZOOM +'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ZOOM +'));
    await tester.pump();
    expect(find.text('1.5X'), findsOneWidget);
    await tester.ensureVisible(find.text('ZOOM -'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ZOOM -'));
    await tester.pump();
    expect(find.text('1.0X'), findsOneWidget);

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
    expect(find.text('VIRTUAL TRACKPAD'), findsOneWidget);

    // Open Virtual Keyboard and verify LIVE diff typing + DRAFT mode + Backspace
    await tester.tap(find.text('KEYB'));
    await tester.pumpAndSettle();
    expect(find.text('LIVE'), findsOneWidget);
    await tester.enterText(find.byType(TextField), ' hi');
    await tester.pump();
    expect(spy.log, contains('text:hi'));
    await tester.tap(find.byIcon(Icons.backspace_outlined));
    await tester.tap(find.byIcon(Icons.keyboard_return));
    await tester.pump();
    expect(spy.log, contains('shortcut:backspace'));
    expect(spy.log, contains('shortcut:enter'));

    // Switch keyboard to DRAFT mode and send batch text
    await tester.tap(find.text('LIVE'));
    await tester.pumpAndSettle();
    expect(find.text('DRAFT'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'tes draft');
    await tester.tap(find.text('KIRIM'));
    await tester.pump();
    expect(spy.log, contains('text:tes draft'));
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    // Test Remote Clean Mode button hides dock, and top-right long-press restores it
    await tester.tap(find.text('CLEAN'));
    await tester.pumpAndSettle();
    expect(find.text('L-CLICK'), findsNothing);
    // Test 2-finger pinch-to-zoom still works in Remote Clean Mode!
    final g1 = await tester.startGesture(const Offset(180, 260), pointer: 20);
    final g2 = await tester.startGesture(const Offset(240, 260), pointer: 21);
    await tester.pump();
    await g1.moveBy(const Offset(-70, 0));
    await g2.moveBy(const Offset(70, 0));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.textContaining('ZOOM'), findsOneWidget);
    await g1.up();
    await g2.up();
    await tester.pumpAndSettle(const Duration(milliseconds: 700));

    // Exit Clean Mode via hidden top-right corner long-press
    final exitZone = find.bySemanticsLabel(
      'Double tap or long press to exit clean feed mode',
    );
    await tester.longPress(exitZone);
    await tester.pumpAndSettle();
    expect(find.text('L-CLICK'), findsOneWidget);

    // Exit REMOTE MODE directly via the STREAM LOCK toggle (1 tap, no Back needed!)
    // -> automatically releases held DRAG button!
    await tester.tap(find.text('STREAM LOCK'));
    await tester.pumpAndSettle();
    expect(spy.log.last, 'btn:left:up');
    expect(find.text('STREAM LOCK'), findsOneWidget);
    expect(find.text('L-CLICK'), findsNothing);

    // Re-enter REMOTE MODE and confirm LOCK button also exits cleanly
    await tester.tap(find.text('REMOTE MODE'));
    await tester.pumpAndSettle();
    expect(find.text('L-CLICK'), findsOneWidget);
    await tester.ensureVisible(find.text('LOCK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('LOCK'));
    await tester.pumpAndSettle();
    expect(find.text('L-CLICK'), findsNothing);
    expect(find.text('STREAM LOCK'), findsOneWidget);
  });
}
