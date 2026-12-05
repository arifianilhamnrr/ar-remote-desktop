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
    expect(initial.presets.length, 3);
    expect(initial.presets.first.layoutMode, StageLayoutMode.splitGameFirst);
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
      layoutMode: StageLayoutMode.splitCamFirst,
      splitRatio: 0.62,
      screenQuarterTurns: 1,
      camQuarterTurns: 3,
      camPaneScale: 1.25,
      camPaneOffsetX: 0.15,
      camPaneOffsetY: -0.1,
      camPaneCover: false,
      orientationLock: StageOrientationLock.portrait,
      bgMode: FacecamBgMode.transparent,
      chatUrl: 'https://tikfinity.zerody.one/widget/chat?cid=99',
      chatShowInClean: true,
      chatWidthFrac: 0.80,
      chatHeightFrac: 0.35,
      chatPosX: 0.12,
      chatPosY: 0.55,
    );
    await store.save(StudioPresetLibrary(
      presets: [...initial.presets, custom],
      lastUsed: custom,
    ));

    final reloaded = await store.load();
    expect(reloaded.presets.length, 4);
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
    expect(loaded.layoutMode, StageLayoutMode.splitCamFirst);
    expect(loaded.splitRatio, closeTo(0.62, 0.001));
    expect(loaded.screenQuarterTurns, 1);
    expect(loaded.camQuarterTurns, 3);
    expect(loaded.camPaneScale, closeTo(1.25, 0.001));
    expect(loaded.camPaneOffsetX, closeTo(0.15, 0.001));
    expect(loaded.camPaneOffsetY, closeTo(-0.1, 0.001));
    expect(loaded.camPaneCover, isFalse);
    expect(loaded.orientationLock, StageOrientationLock.portrait);
    expect(loaded.bgMode, FacecamBgMode.transparent);
    expect(loaded.chatUrl, 'https://tikfinity.zerody.one/widget/chat?cid=99');
    expect(loaded.chatShowInClean, isTrue);
    expect(loaded.chatWidthFrac, closeTo(0.80, 0.001));
    expect(loaded.chatHeightFrac, closeTo(0.35, 0.001));
    expect(loaded.chatPosX, closeTo(0.12, 0.001));
    expect(loaded.chatPosY, closeTo(0.55, 0.001));
    expect(reloaded.lastUsed?.name, 'MLBB');
    expect(reloaded.lastUsed?.screenOffsetY, closeTo(-0.42, 0.001));
    expect(reloaded.lastUsed?.layoutMode, StageLayoutMode.splitCamFirst);
  });
}
