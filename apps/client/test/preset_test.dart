import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ar_client/features/facecam/facecam_shapes.dart';
import 'package:ar_client/features/facecam/studio_preset.dart';
import 'package:ar_client/theme/brutal_tokens.dart';

void main() {
  test('StudioPresetStore persists custom presets and lastUsed session', () async {
    final tmp = await Directory.systemTemp.createTemp('ar_preset_test_');
    addTearDown(() async {
      if (await tmp.exists()) {
        await tmp.delete(recursive: true);
      }
    });

    final store = StudioPresetStore(overrideDir: tmp);
    final initial = await store.load();
    expect(initial.presets.length, 2);
    expect(initial.lastUsed, isNull);

    final custom = StudioPreset(
      id: 'mlbb-1',
      name: 'MLBB',
      shape: FacecamShape.hexagon,
      offsetX: 44,
      offsetY: 160,
      scale: 1.4,
      borderWidth: 5,
      borderColorValue: BrutalColors.white.toARGB32(),
      shadowColorValue: BrutalColors.mint.toARGB32(),
      frontCamera: false,
      mirrored: false,
      torchLevel: 0.6,
      gameVolume: 0.7,
      micGain: 0.9,
      screenScale: 1.45,
      screenOffsetX: -0.2,
      screenOffsetY: -0.42,
      screenCover: true,
    );
    await store.save(StudioPresetLibrary(
      presets: [...initial.presets, custom],
      lastUsed: custom,
    ));

    final reloaded = await store.load();
    expect(reloaded.presets.length, 3);
    final loaded = reloaded.presets.last;
    expect(loaded.name, 'MLBB');
    expect(loaded.shape, FacecamShape.hexagon);
    expect(loaded.offsetX, 44);
    expect(loaded.frontCamera, isFalse);
    expect(loaded.torchLevel, closeTo(0.6, 0.001));
    expect(loaded.gameVolume, closeTo(0.7, 0.001));
    expect(loaded.micGain, closeTo(0.9, 0.001));
    expect(loaded.screenScale, closeTo(1.45, 0.001));
    expect(loaded.screenOffsetX, closeTo(-0.2, 0.001));
    expect(loaded.screenOffsetY, closeTo(-0.42, 0.001));
    expect(loaded.screenCover, isTrue);
    expect(reloaded.lastUsed?.name, 'MLBB');
    expect(reloaded.lastUsed?.screenOffsetY, closeTo(-0.42, 0.001));
  });
}
