import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color, Offset;

import '../../core/ios_system_bridge.dart';
import '../../theme/brutal_tokens.dart';
import 'facecam_shapes.dart';

/// Saved Facecam, Screen Mirror viewport & Audio studio configuration (`F-22`).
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
      };

  static StudioPreset fromJson(Map<String, dynamic> json) {
    final shapeName = json['shape'] as String?;
    final shape = FacecamShape.values.firstWhere(
      (s) => s.name == shapeName,
      orElse: () => FacecamShape.circle,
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
