import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color, Offset;

import '../../core/ios_system_bridge.dart';
import '../../theme/brutal_tokens.dart';
import 'facecam_shapes.dart';

/// Canvas layout mode combining Screen Mirror and iPhone Webcam (`F-20`).
enum StageLayoutMode {
  floating,
  splitGameFirst,
  splitCamFirst,
}

extension StageLayoutModeLabel on StageLayoutMode {
  String get label => switch (this) {
        StageLayoutMode.floating => 'FLOATING',
        StageLayoutMode.splitGameFirst => 'GAME ATAS',
        StageLayoutMode.splitCamFirst => 'CAM ATAS',
      };

  String get shortTag => switch (this) {
        StageLayoutMode.floating => 'FLOAT',
        StageLayoutMode.splitGameFirst => 'SPLIT↓',
        StageLayoutMode.splitCamFirst => 'SPLIT↑',
      };
}

/// Device screen orientation lock for Live Stage.
enum StageOrientationLock {
  auto,
  portrait,
  landscape,
}

extension StageOrientationLockLabel on StageOrientationLock {
  String get label => switch (this) {
        StageOrientationLock.auto => 'AUTO',
        StageOrientationLock.portrait => 'PORTRAIT',
        StageOrientationLock.landscape => 'LANDSCAPE',
      };
}

/// Saved Facecam, Split Layout, Rotation, Screen Mirror viewport & Audio
/// studio configuration (`F-20`, `F-22`).
class StudioPreset {
  const StudioPreset({
    required this.id,
    required this.name,
    this.shape = FacecamShape.circle,
    this.offsetX = 20.0,
    this.offsetY = 110.0,
    this.scale = 1.0,
    this.borderWidth = 4.0,
    this.borderColorValue = 0xFF0A0A0A,
    this.shadowColorValue = 0xFFFFE500,
    this.showLiveTag = true,
    this.frontCamera = true,
    this.mirrored = true,
    this.safeArea = false,
    this.torchLevel = 0.85,
    this.gameVolume = 0.85,
    this.gameMuted = false,
    this.micGain = 0.85,
    this.screenScale = 1.0,
    this.screenOffsetX = 0.0,
    this.screenOffsetY = 0.0,
    this.screenCover = false,
    this.layoutMode = StageLayoutMode.floating,
    this.splitRatio = 0.50,
    this.screenQuarterTurns = 0,
    this.camQuarterTurns = 0,
    this.camPaneScale = 1.0,
    this.camPaneOffsetX = 0.0,
    this.camPaneOffsetY = 0.0,
    this.camPaneCover = true,
    this.orientationLock = StageOrientationLock.auto,
    this.bgMode = FacecamBgMode.off,
    this.chatUrl = '',
    this.chatShowInClean = false,
    this.chatWidthFrac = 0.72,
    this.chatHeightFrac = 0.28,
    this.chatPosX = 0.04,
    this.chatPosY = 0.62,
  });

  final String id;
  final String name;
  final FacecamShape shape;
  final double offsetX;
  final double offsetY;
  final double scale;
  final double borderWidth;
  final int borderColorValue;
  final int? shadowColorValue;
  final bool showLiveTag;
  final bool frontCamera;
  final bool mirrored;
  final bool safeArea;
  final double torchLevel;
  final double gameVolume;
  final bool gameMuted;
  final double micGain;
  /// Screen mirror zoom (`0.40 .. 2.50`).
  final double screenScale;
  /// Normalized screen horizontal shift (`-1.0 .. 1.0`).
  final double screenOffsetX;
  /// Normalized screen vertical shift (`-1.0 .. 1.0`).
  final double screenOffsetY;
  /// `false` = FIT (contain), `true` = FILL (cover).
  final bool screenCover;
  /// Floating overlay vs Split-Screen (Game Top / Cam Bottom or Cam Top / Game Bottom).
  final StageLayoutMode layoutMode;
  /// Split pane ratio for the top/left pane (`0.25 .. 0.75`).
  final double splitRatio;
  /// Screen mirror rotation in 90-degree increments (`0..3` -> `0°/90°/180°/270°`).
  final int screenQuarterTurns;
  /// Webcam rotation in 90-degree increments (`0..3` -> `0°/90°/180°/270°`).
  final int camQuarterTurns;
  /// Webcam zoom when docked in split-screen mode (`0.40 .. 2.50`).
  final double camPaneScale;
  /// Normalized webcam horizontal pan in split-screen mode (`-1.0 .. 1.0`).
  final double camPaneOffsetX;
  /// Normalized webcam vertical pan in split-screen mode (`-1.0 .. 1.0`).
  final double camPaneOffsetY;
  /// `true` = FILL (cover), `false` = FIT (contain) in split-screen mode.
  final bool camPaneCover;
  /// Screen orientation lock (`auto`, `portrait`, `landscape`).
  final StageOrientationLock orientationLock;
  /// On-device Apple Vision background removal / replacement mode.
  final FacecamBgMode bgMode;
  /// Last saved Live Chat / Widget URL.
  final String chatUrl;
  /// Whether the Live Chat overlay remains visible in Clean Feed Mode.
  final bool chatShowInClean;
  /// Live Chat overlay width fraction (`0.40 .. 0.96`).
  final double chatWidthFrac;
  /// Live Chat overlay height fraction (`0.16 .. 0.60`).
  final double chatHeightFrac;
  /// Live Chat normalized X position (`0.0 .. 1.0`).
  final double chatPosX;
  /// Live Chat normalized Y position (`0.0 .. 1.0`).
  final double chatPosY;

  Offset get offset => Offset(offsetX, offsetY);
  Color get borderColor => Color(borderColorValue);
  Color? get shadowColor =>
      shadowColorValue != null ? Color(shadowColorValue!) : null;

  StudioPreset copyWith({
    String? id,
    String? name,
    FacecamShape? shape,
    double? offsetX,
    double? offsetY,
    double? scale,
    double? borderWidth,
    int? borderColorValue,
    int? shadowColorValue,
    bool clearShadow = false,
    bool? showLiveTag,
    bool? frontCamera,
    bool? mirrored,
    bool? safeArea,
    double? torchLevel,
    double? gameVolume,
    bool? gameMuted,
    double? micGain,
    double? screenScale,
    double? screenOffsetX,
    double? screenOffsetY,
    bool? screenCover,
    StageLayoutMode? layoutMode,
    double? splitRatio,
    int? screenQuarterTurns,
    int? camQuarterTurns,
    double? camPaneScale,
    double? camPaneOffsetX,
    double? camPaneOffsetY,
    bool? camPaneCover,
    StageOrientationLock? orientationLock,
    FacecamBgMode? bgMode,
    String? chatUrl,
    bool? chatShowInClean,
    double? chatWidthFrac,
    double? chatHeightFrac,
    double? chatPosX,
    double? chatPosY,
  }) {
    return StudioPreset(
      id: id ?? this.id,
      name: name ?? this.name,
      shape: shape ?? this.shape,
      offsetX: offsetX ?? this.offsetX,
      offsetY: offsetY ?? this.offsetY,
      scale: scale ?? this.scale,
      borderWidth: borderWidth ?? this.borderWidth,
      borderColorValue: borderColorValue ?? this.borderColorValue,
      shadowColorValue:
          clearShadow ? null : (shadowColorValue ?? this.shadowColorValue),
      showLiveTag: showLiveTag ?? this.showLiveTag,
      frontCamera: frontCamera ?? this.frontCamera,
      mirrored: mirrored ?? this.mirrored,
      safeArea: safeArea ?? this.safeArea,
      torchLevel: torchLevel ?? this.torchLevel,
      gameVolume: gameVolume ?? this.gameVolume,
      gameMuted: gameMuted ?? this.gameMuted,
      micGain: micGain ?? this.micGain,
      screenScale: screenScale ?? this.screenScale,
      screenOffsetX: screenOffsetX ?? this.screenOffsetX,
      screenOffsetY: screenOffsetY ?? this.screenOffsetY,
      screenCover: screenCover ?? this.screenCover,
      layoutMode: layoutMode ?? this.layoutMode,
      splitRatio: splitRatio ?? this.splitRatio,
      screenQuarterTurns: screenQuarterTurns ?? this.screenQuarterTurns,
      camQuarterTurns: camQuarterTurns ?? this.camQuarterTurns,
      camPaneScale: camPaneScale ?? this.camPaneScale,
      camPaneOffsetX: camPaneOffsetX ?? this.camPaneOffsetX,
      camPaneOffsetY: camPaneOffsetY ?? this.camPaneOffsetY,
      camPaneCover: camPaneCover ?? this.camPaneCover,
      orientationLock: orientationLock ?? this.orientationLock,
      bgMode: bgMode ?? this.bgMode,
      chatUrl: chatUrl ?? this.chatUrl,
      chatShowInClean: chatShowInClean ?? this.chatShowInClean,
      chatWidthFrac: chatWidthFrac ?? this.chatWidthFrac,
      chatHeightFrac: chatHeightFrac ?? this.chatHeightFrac,
      chatPosX: chatPosX ?? this.chatPosX,
      chatPosY: chatPosY ?? this.chatPosY,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'shape': shape.name,
        'offsetX': offsetX,
        'offsetY': offsetY,
        'scale': scale,
        'borderWidth': borderWidth,
        'borderColorValue': borderColorValue,
        'shadowColorValue': shadowColorValue,
        'showLiveTag': showLiveTag,
        'frontCamera': frontCamera,
        'mirrored': mirrored,
        'safeArea': safeArea,
        'torchLevel': torchLevel,
        'gameVolume': gameVolume,
        'gameMuted': gameMuted,
        'micGain': micGain,
        'screenScale': screenScale,
        'screenOffsetX': screenOffsetX,
        'screenOffsetY': screenOffsetY,
        'screenCover': screenCover,
        'layoutMode': layoutMode.name,
        'splitRatio': splitRatio,
        'screenQuarterTurns': screenQuarterTurns,
        'camQuarterTurns': camQuarterTurns,
        'camPaneScale': camPaneScale,
        'camPaneOffsetX': camPaneOffsetX,
        'camPaneOffsetY': camPaneOffsetY,
        'camPaneCover': camPaneCover,
        'orientationLock': orientationLock.name,
        'bgMode': bgMode.name,
        'chatUrl': chatUrl,
        'chatShowInClean': chatShowInClean,
        'chatWidthFrac': chatWidthFrac,
        'chatHeightFrac': chatHeightFrac,
        'chatPosX': chatPosX,
        'chatPosY': chatPosY,
      };

  static StudioPreset fromJson(Map<String, dynamic> json) {
    final shapeName = json['shape'] as String?;
    final shape = FacecamShape.values.firstWhere(
      (s) => s.name == shapeName,
      orElse: () => FacecamShape.circle,
    );
    final layoutName = json['layoutMode'] as String?;
    final layoutMode = StageLayoutMode.values.firstWhere(
      (m) => m.name == layoutName,
      orElse: () => StageLayoutMode.floating,
    );
    final orientationName = json['orientationLock'] as String?;
    final orientationLock = StageOrientationLock.values.firstWhere(
      (o) => o.name == orientationName,
      orElse: () => StageOrientationLock.auto,
    );
    final bgName = json['bgMode'] as String?;
    final bgMode = FacecamBgMode.values.firstWhere(
      (b) => b.name == bgName,
      orElse: () => FacecamBgMode.off,
    );
    return StudioPreset(
      id: '${json['id'] ?? 'preset'}',
      name: '${json['name'] ?? 'PRESET'}',
      shape: shape,
      offsetX: (json['offsetX'] as num?)?.toDouble() ?? 20.0,
      offsetY: (json['offsetY'] as num?)?.toDouble() ?? 110.0,
      scale: ((json['scale'] as num?)?.toDouble() ?? 1.0).clamp(0.50, 2.50),
      borderWidth: (json['borderWidth'] as num?)?.toDouble() ?? 4.0,
      borderColorValue:
          (json['borderColorValue'] as num?)?.toInt() ?? BrutalColors.ink.toARGB32(),
      shadowColorValue: (json['shadowColorValue'] as num?)?.toInt(),
      showLiveTag: (json['showLiveTag'] as bool?) ?? true,
      frontCamera: (json['frontCamera'] as bool?) ?? true,
      mirrored: (json['mirrored'] as bool?) ?? true,
      safeArea: (json['safeArea'] as bool?) ?? false,
      torchLevel: ((json['torchLevel'] as num?)?.toDouble() ?? 0.85).clamp(0.05, 1.0),
      gameVolume: ((json['gameVolume'] as num?)?.toDouble() ?? 0.85).clamp(0.0, 1.0),
      gameMuted: (json['gameMuted'] as bool?) ?? false,
      micGain: ((json['micGain'] as num?)?.toDouble() ?? 0.85).clamp(0.0, 1.0),
      screenScale: ((json['screenScale'] as num?)?.toDouble() ?? 1.0).clamp(0.40, 2.50),
      screenOffsetX: ((json['screenOffsetX'] as num?)?.toDouble() ?? 0.0).clamp(-1.0, 1.0),
      screenOffsetY: ((json['screenOffsetY'] as num?)?.toDouble() ?? 0.0).clamp(-1.0, 1.0),
      screenCover: (json['screenCover'] as bool?) ?? false,
      layoutMode: layoutMode,
      splitRatio: ((json['splitRatio'] as num?)?.toDouble() ?? 0.50).clamp(0.25, 0.75),
      screenQuarterTurns: ((json['screenQuarterTurns'] as num?)?.toInt() ?? 0) % 4,
      camQuarterTurns: ((json['camQuarterTurns'] as num?)?.toInt() ?? 0) % 4,
      camPaneScale: ((json['camPaneScale'] as num?)?.toDouble() ?? 1.0).clamp(0.40, 2.50),
      camPaneOffsetX: ((json['camPaneOffsetX'] as num?)?.toDouble() ?? 0.0).clamp(-1.0, 1.0),
      camPaneOffsetY: ((json['camPaneOffsetY'] as num?)?.toDouble() ?? 0.0).clamp(-1.0, 1.0),
      camPaneCover: (json['camPaneCover'] as bool?) ?? true,
      orientationLock: orientationLock,
      bgMode: bgMode,
      chatUrl: '${json['chatUrl'] ?? ''}',
      chatShowInClean: (json['chatShowInClean'] as bool?) ?? false,
      chatWidthFrac: ((json['chatWidthFrac'] as num?)?.toDouble() ?? 0.72).clamp(0.40, 0.96),
      chatHeightFrac: ((json['chatHeightFrac'] as num?)?.toDouble() ?? 0.28).clamp(0.16, 0.60),
      chatPosX: ((json['chatPosX'] as num?)?.toDouble() ?? 0.04).clamp(0.0, 1.0),
      chatPosY: ((json['chatPosY'] as num?)?.toDouble() ?? 0.62).clamp(0.0, 1.0),
    );
  }
}

class StudioPresetLibrary {
  const StudioPresetLibrary({
    required this.presets,
    this.lastUsed,
  });

  final List<StudioPreset> presets;
  final StudioPreset? lastUsed;
}

/// JSON file persistence for Studio Presets (works on iOS, Android, macOS, Linux, Windows).
class StudioPresetStore {
  StudioPresetStore({this.overrideDir});

  final Directory? overrideDir;

  static List<StudioPreset> starterPresets() => <StudioPreset>[
        StudioPreset(
          id: 'starter-tiktok-split',
          name: 'TIKTOK SPLIT 50/50',
          shape: FacecamShape.brutalSquare,
          borderWidth: 4,
          borderColorValue: BrutalColors.yellow.toARGB32(),
          shadowColorValue: null,
          showLiveTag: true,
          layoutMode: StageLayoutMode.splitGameFirst,
          splitRatio: 0.48,
          screenScale: 1.0,
          screenCover: false,
          camPaneScale: 1.0,
          camPaneCover: true,
        ),
        StudioPreset(
          id: 'starter-tiktok-portrait',
          name: 'TIKTOK TOP + CIRCLE',
          shape: FacecamShape.circle,
          offsetX: 20,
          offsetY: 290,
          scale: 0.95,
          borderWidth: 4,
          borderColorValue: BrutalColors.ink.toARGB32(),
          shadowColorValue: BrutalColors.yellow.toARGB32(),
          showLiveTag: true,
          screenScale: 1.0,
          screenOffsetX: 0.0,
          screenOffsetY: -0.35,
          screenCover: false,
          layoutMode: StageLayoutMode.floating,
        ),
        StudioPreset(
          id: 'starter-brutal-card',
          name: 'FULLSCREEN + CARD',
          shape: FacecamShape.verticalCard,
          offsetX: 16,
          offsetY: 88,
          scale: 0.9,
          borderWidth: 5,
          borderColorValue: BrutalColors.white.toARGB32(),
          shadowColorValue: BrutalColors.magenta.toARGB32(),
          showLiveTag: true,
          screenScale: 1.0,
          screenOffsetX: 0.0,
          screenOffsetY: 0.0,
          screenCover: false,
          layoutMode: StageLayoutMode.floating,
        ),
      ];

  Future<File> _file() async {
    final dir = overrideDir ?? await IosSystemBridge.getSupportDirectory();
    return File('${dir.path}/studio_presets.json');
  }

  Future<StudioPresetLibrary> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) {
        return StudioPresetLibrary(presets: starterPresets());
      }
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final listRaw = decoded['presets'] as List<dynamic>? ?? const [];
      final presets = listRaw
          .whereType<Map<String, dynamic>>()
          .map(StudioPreset.fromJson)
          .toList();
      final lastRaw = decoded['lastUsed'];
      final lastUsed =
          lastRaw is Map<String, dynamic> ? StudioPreset.fromJson(lastRaw) : null;
      return StudioPresetLibrary(
        presets: presets.isEmpty ? starterPresets() : presets,
        lastUsed: lastUsed,
      );
    } catch (_) {
      return StudioPresetLibrary(presets: starterPresets());
    }
  }

  Future<void> save(StudioPresetLibrary library) async {
    try {
      final file = await _file();
      final payload = <String, dynamic>{
        'version': 1,
        'presets': library.presets.map((p) => p.toJson()).toList(),
        'lastUsed': library.lastUsed?.toJson(),
      };
      await file.writeAsString(jsonEncode(payload));
    } catch (_) {
      // Non-fatal in restricted/test environments.
    }
  }
}
