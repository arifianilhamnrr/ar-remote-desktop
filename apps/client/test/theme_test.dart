import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ar_client/features/facecam/facecam_shapes.dart';
import 'package:ar_client/theme/brutal_tokens.dart';
import 'package:ar_client/theme/brutal_widgets.dart';

void main() {
  testWidgets('brutal button is tappable and uppercase', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      theme: BrutalTheme.light,
      home: Scaffold(
        body: Center(
          child: BrutalButton(label: 'connect', onPressed: () => taps++),
        ),
      ),
    ));

    expect(find.text('CONNECT'), findsOneWidget);
    await tester.tap(find.text('CONNECT'));
    expect(taps, 1);
  });

  test('every facecam shape produces a drawable path', () {
    for (final shape in FacecamShape.values) {
      final path = FacecamClipper(shape: shape, ratio: 1).getClip(
        const Size(160, 160),
      );
      expect(path.getBounds().isEmpty, isFalse, reason: shape.label);
    }
  });

  test('hard shadow uses zero blur', () {
    expect(BrutalTokens.elevated.single.blurRadius, 0);
    expect(BrutalTokens.elevated.single.spreadRadius, 0);
  });
}
