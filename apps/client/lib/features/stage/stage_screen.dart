import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/ios_system_bridge.dart';
import '../../core/rust_bridge.dart';
import '../../core/webrtc_client.dart';
import '../../src/bridge/generated/api.dart' show TelemetryDto;
import '../../theme/brutal_tokens.dart';
import '../../theme/brutal_widgets.dart';
import '../facecam/facecam_controller.dart';
import '../facecam/facecam_shapes.dart';
import '../facecam/studio_preset.dart';

/// Layar 2 — Live Stage (streaming & customizable Neobrutalism Facecam canvas).
///
/// Camera starts **OFF by default** when connecting to save battery/heat and
/// privacy; users toggle `CAM ON` when ready and can save/load named Studio
/// Presets (`F-22`), toggle rear LED Flash/Torch, and adjust iPhone Mic Gain.
class StageScreen extends StatefulWidget {
  const StageScreen({
    super.key,
    required this.telemetry,
    this.hostName,
    this.hostIp,
    this.hostPort = 7878,
    this.sessionToken,
    this.enableLiveCamera = true,
    this.presetStore,
  });

  final TelemetryDto telemetry;
  final String? hostName;
  final String? hostIp;
  final int hostPort;
  final String? sessionToken;
  final bool enableLiveCamera;
  final StudioPresetStore? presetStore;

  @override
  State<StageScreen> createState() => _StageScreenState();
}

class _StageScreenState extends State<StageScreen> {
  bool _cleanMode = false;
  bool _remoteMode = false;
  /// Default OFF so connecting to the laptop never turns on the iPhone camera automatically.
  bool _camOn = false;
  bool _safeArea = false;
  bool _muted = false;
  bool _showLiveTag = true;
  double _gameVolume = 0.85;
  double _micGain = 0.85;
  bool _micGainSettable = false;

  FacecamShape _shape = FacecamShape.circle;
  double _borderWidth = 4;
  Color _borderColor = BrutalColors.ink;
  Color? _shadowColor = BrutalColors.yellow;
  Offset _camOffset = const Offset(20, 110);
  double _camScale = 1.0;
  double _scaleAtGestureStart = 1.0;

  WebrtcClient? _client;
  final FacecamController _facecam = FacecamController();
  late final StudioPresetStore _presetStore;
  List<StudioPreset> _presets = StudioPresetStore.starterPresets();
  String? _activePresetId;

  TelemetryDto? _liveTelemetry;
  String _statusText = 'PREVIEW MODE';
  String? _connectionError;
  bool _replayKitReady = false;
  int _activePointers = 0;

  bool get _hasHost =>
      widget.hostIp != null &&
      widget.sessionToken != null &&
      widget.sessionToken!.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _presetStore = widget.presetStore ?? StudioPresetStore();
    IosSystemBridge.setWakelock(true);
    _initAudioAndPresets();
    if (_hasHost) {
      _connect();
    }
  }

  Future<void> _initAudioAndPresets() async {
    final audioOk = await IosSystemBridge.configureReplayKitAudio();
    final micStatus = await IosSystemBridge.getMicGainStatus();
    final library = await _presetStore.load();
    if (!mounted) return;
    setState(() {
      _replayKitReady = audioOk;
      _micGainSettable = micStatus.settable;
      _micGain = micStatus.gain;
      _presets = library.presets;
      if (library.lastUsed != null) {
        _applyPresetStateOnly(library.lastUsed!);
      }
    });
    if (_micGainSettable) {
      await IosSystemBridge.setMicGain(_micGain);
    }
  }

  StudioPreset _captureCurrentPreset({required String id, required String name}) {
    return StudioPreset(
      id: id,
      name: name,
      shape: _shape,
      offsetX: _camOffset.dx,
      offsetY: _camOffset.dy,
      scale: _camScale,
      borderWidth: _borderWidth,
      borderColorValue: _borderColor.toARGB32(),
      shadowColorValue: _shadowColor?.toARGB32(),
      showLiveTag: _showLiveTag,
      frontCamera: _facecam.isFrontCamera,
      mirrored: _facecam.isMirrored,
      safeArea: _safeArea,
      torchLevel: _facecam.torchLevel,
      gameVolume: _gameVolume,
      gameMuted: _muted,
      micGain: _micGain,
    );
  }

  void _applyPresetStateOnly(StudioPreset preset) {
    _shape = preset.shape;
    _camOffset = preset.offset;
    _camScale = preset.scale;
    _borderWidth = preset.borderWidth;
    _borderColor = preset.borderColor;
    _shadowColor = preset.shadowColor;
    _showLiveTag = preset.showLiveTag;
    _safeArea = preset.safeArea;
    _gameVolume = preset.gameVolume;
    _muted = preset.gameMuted;
    _micGain = preset.micGain;
    _facecam.configurePreferences(
      frontCamera: preset.frontCamera,
      mirrored: preset.mirrored,
      torchLevel: preset.torchLevel,
    );
  }

  Future<void> _applyPreset(StudioPreset preset) async {
    setState(() {
      _activePresetId = preset.id;
      _applyPresetStateOnly(preset);
    });
    if (_camOn && widget.enableLiveCamera) {
      await _facecam.switchCamera(toFront: preset.frontCamera);
    }
    _client?.setAudioMuted(_muted);
    await _client?.setAudioVolume(_gameVolume);
    if (_micGainSettable) {
      await IosSystemBridge.setMicGain(_micGain);
    }
    await _persistLibrary();
    if (mounted) setState(() {});
  }

  Future<void> _persistLibrary() async {
    final last = _captureCurrentPreset(id: 'last-session', name: 'LAST SESSION');
    await _presetStore.save(StudioPresetLibrary(presets: _presets, lastUsed: last));
  }

  Future<void> _connect() async {
    setState(() {
      _statusText = 'CONNECTING...';
      _connectionError = null;
    });
    final client = WebrtcClient(
      hostIp: widget.hostIp!,
      port: widget.hostPort,
      sessionToken: widget.sessionToken!,
      onStream: () {
        if (mounted) {
          _client?.setAudioVolume(_gameVolume);
          if (_muted) _client?.setAudioMuted(true);
          setState(() {});
        }
      },
      onTelemetry: (dto) {
        if (mounted) {
          setState(() => _liveTelemetry = dto);
        }
      },
      onStatusChanged: (status) {
        if (mounted) {
          setState(() => _statusText = status);
        }
      },
    );
    _client = client;
    try {
      await client.connect();
      if (mounted) setState(() {});
    } catch (error) {
      await client.dispose();
      if (mounted) {
        setState(() {
          _client = null;
          _statusText = 'CONNECT FAILED';
          _connectionError = '$error';
        });
      }
    }
  }

  @override
  void dispose() {
    IosSystemBridge.setWakelock(false);
    _client?.dispose();
    _facecam.dispose();
    super.dispose();
  }

  void _hint(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text, style: BrutalTokens.mono.copyWith(color: BrutalColors.ink)),
        backgroundColor: BrutalColors.yellow,
        duration: const Duration(seconds: 3),
        action: action,
      ),
    );
  }

  Future<void> _toggleCamera() async {
    final next = !_camOn;
    setState(() => _camOn = next);
    if (!widget.enableLiveCamera) return;
    if (next) {
      await _facecam.start();
    } else {
      await _facecam.stop();
    }
    if (mounted) setState(() {});
  }

  Future<void> _toggleTorch({VoidCallback? onUpdated}) async {
    if (_facecam.isFrontCamera) {
      _hint(
        'Flash LED hanya di kamera belakang.',
        action: SnackBarAction(
          label: 'PAKAI BELAKANG',
          textColor: BrutalColors.ink,
          onPressed: () async {
            if (!_camOn) {
              setState(() => _camOn = true);
              if (widget.enableLiveCamera) {
                _facecam.configurePreferences(
                  frontCamera: false,
                  mirrored: false,
                );
                await _facecam.start();
              }
            } else {
              await _facecam.switchCamera(toFront: false);
            }
            await _facecam.setTorch(true);
            await _persistLibrary();
            if (mounted) setState(() {});
            onUpdated?.call();
          },
        ),
      );
      return;
    }
    if (!_camOn && widget.enableLiveCamera) {
      setState(() => _camOn = true);
      await _facecam.start();
    }
    final next = !_facecam.isTorchOn;
    final ok = await _facecam.setTorch(next);
    if (!ok && next) {
      _hint('Flash/Torch tidak tersedia di perangkat ini.');
    }
    await _persistLibrary();
    if (mounted) setState(() {});
    onUpdated?.call();
  }

  void _openPresets() {
    showBrutalSheet<void>(
      context: context,
      scrim: false,
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          void refresh() {
            if (mounted) setState(() {});
            setSheetState(() {});
          }

          Future<void> createNewPreset() async {
            final nameController = TextEditingController();
            final name = await showDialog<String>(
              context: sheetCtx,
              builder: (dlgCtx) => AlertDialog(
                backgroundColor: BrutalColors.paper,
                title: Text('SIMPAN PRESET BARU',
                    style: Theme.of(context).textTheme.titleLarge),
                content: TextField(
                  controller: nameController,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'NAMA PRESET',
                    hintText: 'MISAL: VALORANT / MLBB / CHILL',
                    filled: true,
                    fillColor: BrutalColors.white,
                    border: OutlineInputBorder(
                      borderSide: BorderSide(
                          color: BrutalColors.ink, width: BrutalTokens.stroke),
                    ),
                  ),
                ),
                actions: [
                  BrutalButton(
                    label: 'BATAL',
                    small: true,
                    variant: BrutalVariant.ghost,
                    onPressed: () => Navigator.pop(dlgCtx),
                  ),
                  BrutalButton(
                    label: 'SIMPAN',
                    small: true,
                    variant: BrutalVariant.mint,
                    onPressed: () {
                      final trimmed = nameController.text.trim();
                      if (trimmed.isNotEmpty) {
                        Navigator.pop(dlgCtx, trimmed.toUpperCase());
                      }
                    },
                  ),
                ],
              ),
            );
            if (name == null || name.isEmpty) return;
            final id = 'preset-${DateTime.now().millisecondsSinceEpoch}';
            final preset = _captureCurrentPreset(id: id, name: name);
            _presets = [..._presets, preset];
            _activePresetId = id;
            await _persistLibrary();
            refresh();
            _hint('Preset "$name" tersimpan!');
          }

          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('STUDIO PRESETS',
                        style: Theme.of(context).textTheme.titleLarge),
                    BrutalBadge(
                      label: '${_presets.length} SAVED',
                      color: BrutalColors.yellow,
                      small: true,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                BrutalButton(
                  label: '+ SIMPAN SETTINGAN SAAT INI',
                  icon: Icons.bookmark_add,
                  small: true,
                  variant: BrutalVariant.primary,
                  expanded: true,
                  onPressed: createNewPreset,
                ),
                const SizedBox(height: 14),
                for (final preset in _presets) ...[
                  BrutalCard(
                    color: preset.id == _activePresetId
                        ? BrutalColors.yellow
                        : BrutalColors.white,
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(preset.name,
                                  style: Theme.of(context).textTheme.titleMedium),
                              const SizedBox(height: 4),
                              Text(
                                '${preset.shape.label} • ${preset.frontCamera ? "FRONT" : "BACK"} • VOL ${(preset.gameVolume * 100).round()}%',
                                style: BrutalTokens.mono.copyWith(fontSize: 10.5),
                              ),
                            ],
                          ),
                        ),
                        BrutalButton(
                          label: 'LOAD',
                          small: true,
                          variant: BrutalVariant.mint,
                          onPressed: () async {
                            await _applyPreset(preset);
                            refresh();
                            _hint('Preset "${preset.name}" dimuat');
                          },
                        ),
                        const SizedBox(width: 6),
                        BrutalButton(
                          label: '↻',
                          small: true,
                          variant: BrutalVariant.blue,
                          onPressed: () async {
                            final updated = _captureCurrentPreset(
                                id: preset.id, name: preset.name);
                            _presets = [
                              for (final p in _presets)
                                if (p.id == preset.id) updated else p,
                            ];
                            _activePresetId = preset.id;
                            await _persistLibrary();
                            refresh();
                            _hint('Preset "${preset.name}" diperbarui');
                          },
                        ),
                        if (_presets.length > 1) ...[
                          const SizedBox(width: 6),
                          BrutalButton(
                            label: '✕',
                            small: true,
                            variant: BrutalVariant.danger,
                            onPressed: () async {
                              _presets = _presets
                                  .where((p) => p.id != preset.id)
                                  .toList();
                              if (_activePresetId == preset.id) {
                                _activePresetId = null;
                              }
                              await _persistLibrary();
                              refresh();
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                const SizedBox(height: 8),
                BrutalButton(
                  label: 'DONE',
                  expanded: true,
                  variant: BrutalVariant.ghost,
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openCamStudio() {
    showBrutalSheet<void>(
      context: context,
      scrim: false,
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          void update(VoidCallback fn) {
            setState(fn);
            setSheetState(() {});
            _persistLibrary();
          }

          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('CAM STUDIO',
                        style: Theme.of(context).textTheme.titleLarge),
                    BrutalButton(
                      label: _camOn ? 'CAM OFF' : 'CAM ON',
                      small: true,
                      variant: _camOn ? BrutalVariant.danger : BrutalVariant.mint,
                      onPressed: () async {
                        await _toggleCamera();
                        setSheetState(() {});
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    BrutalButton(
                      label: _facecam.isFrontCamera ? 'LENS: FRONT' : 'LENS: BACK',
                      icon: Icons.cameraswitch,
                      small: true,
                      variant: BrutalVariant.blue,
                      onPressed: () async {
                        await _facecam.switchCamera();
                        update(() {});
                      },
                    ),
                    BrutalButton(
                      label: _facecam.isTorchOn ? 'FLASH: ON' : 'FLASH: OFF',
                      icon: _facecam.isTorchOn ? Icons.flash_on : Icons.flash_off,
                      small: true,
                      variant: _facecam.isTorchOn
                          ? BrutalVariant.primary
                          : BrutalVariant.ghost,
                      onPressed: () => _toggleTorch(onUpdated: () => setSheetState(() {})),
                    ),
                    BrutalButton(
                      label: _facecam.isMirrored ? 'MIRROR: ON' : 'MIRROR: OFF',
                      icon: Icons.flip,
                      small: true,
                      variant: _facecam.isMirrored
                          ? BrutalVariant.primary
                          : BrutalVariant.ghost,
                      onPressed: () => update(_facecam.toggleMirror),
                    ),
                    BrutalButton(
                      label: _showLiveTag ? 'TAG: LIVE' : 'TAG: OFF',
                      small: true,
                      variant: _showLiveTag
                          ? BrutalVariant.danger
                          : BrutalVariant.ghost,
                      onPressed: () => update(() => _showLiveTag = !_showLiveTag),
                    ),
                  ],
                ),
                if (!_facecam.isFrontCamera) ...[
                  const SizedBox(height: 14),
                  BrutalSlider(
                    label: 'FLASH BRIGHTNESS',
                    value: _facecam.torchLevel,
                    color: BrutalColors.yellow,
                    onChanged: (value) async {
                      if (_facecam.isTorchOn) {
                        await _facecam.setTorch(true, level: value);
                      } else {
                        _facecam.configurePreferences(
                          frontCamera: _facecam.isFrontCamera,
                          mirrored: _facecam.isMirrored,
                          torchLevel: value,
                        );
                      }
                      update(() {});
                    },
                  ),
                ],
                const SizedBox(height: 18),
                Text('SHAPE', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final shape in FacecamShape.values)
                      BrutalButton(
                        label: shape.label,
                        small: true,
                        variant: shape == _shape
                            ? BrutalVariant.primary
                            : BrutalVariant.ghost,
                        onPressed: () => update(() => _shape = shape),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Text('BORDER', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final width in [0.0, 3.0, 5.0])
                      BrutalButton(
                        label: '${width.toInt()}PX',
                        small: true,
                        variant: _borderWidth == width
                            ? BrutalVariant.primary
                            : BrutalVariant.ghost,
                        onPressed: () => update(() => _borderWidth = width),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final color in [
                      BrutalColors.ink,
                      BrutalColors.white,
                      BrutalColors.yellow,
                      BrutalColors.magenta,
                      BrutalColors.mint,
                    ])
                      GestureDetector(
                        onTap: () => update(() => _borderColor = color),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: color,
                            border: Border.all(
                              color: BrutalColors.ink,
                              width: color == _borderColor ? 5 : 2,
                            ),
                            borderRadius:
                                const BorderRadius.all(BrutalTokens.radiusBadge),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Text('HARD SHADOW', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final entry in <(String, Color?)>[
                      ('NONE', null),
                      ('YELLOW', BrutalColors.yellow),
                      ('PINK', BrutalColors.magenta),
                      ('MINT', BrutalColors.mint),
                      ('BLACK', BrutalColors.ink),
                    ])
                      BrutalButton(
                        label: entry.$1,
                        small: true,
                        variant: _shadowColor == entry.$2
                            ? BrutalVariant.primary
                            : BrutalVariant.ghost,
                        onPressed: () => update(() => _shadowColor = entry.$2),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                BrutalToggle(
                  value: _safeArea,
                  onLabel: 'TIKTOK SAFE-AREA ON',
                  offLabel: 'TIKTOK SAFE-AREA OFF',
                  onChanged: (value) => update(() => _safeArea = value),
                ),
                const SizedBox(height: 18),
                BrutalButton(
                  label: 'DONE',
                  variant: BrutalVariant.mint,
                  expanded: true,
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openAudio() {
    // Refresh live hardware mic gain support every time mixer opens.
    IosSystemBridge.getMicGainStatus().then((status) {
      if (mounted) {
        setState(() {
          _micGainSettable = status.settable;
          if (status.settable) _micGain = status.gain;
        });
      }
    });

    showBrutalSheet<void>(
      context: context,
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          void update(VoidCallback fn) {
            setState(fn);
            setSheetState(() {});
            _persistLibrary();
          }

          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('AUDIO MIXER', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 18),
                BrutalSlider(
                  label: 'LAPTOP GAME AUDIO',
                  value: _gameVolume,
                  color: BrutalColors.mint,
                  onChanged: (value) {
                    update(() => _gameVolume = value);
                    _client?.setAudioVolume(value);
                  },
                ),
                const SizedBox(height: 14),
                BrutalToggle(
                  value: _muted,
                  onLabel: 'GAME AUDIO MUTED',
                  offLabel: 'GAME AUDIO LIVE',
                  onChanged: (value) {
                    update(() => _muted = value);
                    _client?.setAudioMuted(value);
                  },
                ),
                const SizedBox(height: 20),
                BrutalSlider(
                  label: _micGainSettable
                      ? 'IPHONE MIC GAIN (HW)'
                      : 'IPHONE MIC GAIN (SYSTEM/TIKTOK)',
                  value: _micGain,
                  color: _micGainSettable ? BrutalColors.yellow : BrutalColors.orange,
                  onChanged: (value) async {
                    final status = await IosSystemBridge.setMicGain(value);
                    update(() {
                      _micGainSettable = status.settable;
                      _micGain = status.settable ? status.gain : value;
                    });
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  _micGainSettable
                      ? 'Gain mic iPhone diatur langsung lewat hardware AVAudioSession.'
                      : 'Mode iOS/ReplayKit saat ini mengunci gain mic di sisi sistem/TikTok. Atur slider LAPTOP GAME AUDIO untuk menyeimbangkan suara game vs suara kamu.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 12),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    BrutalBadge(
                      label: _replayKitReady
                          ? 'REPLAYKIT 48KHZ READY'
                          : 'IOS AUDIO: MIX+SPEAKER',
                      color: BrutalColors.mint,
                      small: true,
                    ),
                    BrutalBadge(
                      label: (_client?.hasAudio ?? false)
                          ? 'OPUS TRACK: ACTIVE'
                          : 'OPUS TRACK: WAITING',
                      color: (_client?.hasAudio ?? false)
                          ? BrutalColors.yellow
                          : BrutalColors.orange,
                      small: true,
                    ),
                    BrutalBadge(
                      label: _micGainSettable ? 'MIC HW: ACTIVE' : 'MIC: SYSTEM LOCKED',
                      color: _micGainSettable ? BrutalColors.blue : BrutalColors.paperAlt,
                      small: true,
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                BrutalButton(
                  label: 'DONE',
                  expanded: true,
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openQuality() {
    final defaultConfig = RustBridge.defaultConfig();
    final softwareConfig = RustBridge.softwareConfig();
    showBrutalSheet<void>(
      context: context,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('STREAM & DIAGNOSTICS',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 14),
            BrutalBadge(
              label: 'HOST ${widget.hostIp ?? "OFFLINE"}:${widget.hostPort} ($_statusText)',
              color: BrutalColors.blue,
              small: true,
            ),
            const SizedBox(height: 10),
            BrutalBadge(
              label:
                  'DEFAULT ${defaultConfig.width}x${defaultConfig.height}@${defaultConfig.fps}',
            ),
            const SizedBox(height: 8),
            BrutalBadge(
              label:
                  'SW PROFILE ${softwareConfig.width}x${softwareConfig.height}@${softwareConfig.fps}',
              color: BrutalColors.orange,
            ),
            const SizedBox(height: 16),
            if (_hasHost)
              BrutalButton(
                label: 'REFRESH VIDEO KEYFRAME (IDR)',
                icon: Icons.refresh,
                small: true,
                variant: BrutalVariant.primary,
                expanded: true,
                onPressed: () {
                  _client?.requestKeyframe();
                  Navigator.pop(context);
                  _hint('Requested fresh IDR keyframe from laptop');
                },
              ),
            const SizedBox(height: 10),
            BrutalButton(
              label: 'DISCONNECT & BACK',
              icon: Icons.exit_to_app,
              small: true,
              variant: BrutalVariant.danger,
              expanded: true,
              onPressed: () {
                Navigator.pop(context);
                Navigator.pop(context);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = _liveTelemetry ?? widget.telemetry;
    final hasLiveVideo = _client != null && _client!.hasStream;

    return Scaffold(
      backgroundColor: BrutalColors.stage,
      body: Listener(
        onPointerDown: (_) {
          _activePointers += 1;
          if (_cleanMode && _activePointers >= 3) {
            setState(() => _cleanMode = false);
          }
        },
        onPointerUp: (_) => _activePointers = (_activePointers - 1).clamp(0, 10),
        onPointerCancel: (_) =>
            _activePointers = (_activePointers - 1).clamp(0, 10),
        child: Stack(
          children: [
            // Layer 1: Laptop Video Stream (isolated RepaintBoundary for 0-jank facecam drag)
            Positioned.fill(
              child: RepaintBoundary(
                child: GestureDetector(
                  onTap: _remoteMode
                      ? () => _hint('REMOTE CLICK: FASE 2')
                      : null,
                  child: hasLiveVideo
                      ? RTCVideoView(
                          _client!.renderer,
                          objectFit:
                              RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                        )
                      : Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(horizontal: 28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _hasHost ? Icons.cast_connected : Icons.videocam,
                                  size: 64,
                                  color: BrutalColors.yellow.withValues(alpha: 0.7),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  _hasHost ? _statusText : 'FACECAM STUDIO PREVIEW',
                                  style: BrutalTokens.display.copyWith(
                                    color: BrutalColors.white,
                                    fontSize: 20,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  _connectionError ??
                                      (_hasHost
                                          ? 'Menunggu stream H.264 + Opus dari ${widget.hostName ?? widget.hostIp}...'
                                          : 'Tekan CAM ON untuk menyalakan kamera, atur bentuk & simpan ke PRESETS.'),
                                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                        color: BrutalColors.white.withValues(alpha: 0.7),
                                      ),
                                  textAlign: TextAlign.center,
                                ),
                                if (_connectionError != null && _hasHost) ...[
                                  const SizedBox(height: 16),
                                  BrutalButton(
                                    label: 'RETRY CONNECT',
                                    small: true,
                                    onPressed: _connect,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                ),
              ),
            ),

            // Layer 2: Live iPhone Facecam Overlay (isolated RepaintBoundary; OFF by default)
            if (_camOn)
              Positioned(
                left: _camOffset.dx,
                top: _camOffset.dy,
                child: RepaintBoundary(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onScaleStart: (_) => _scaleAtGestureStart = _camScale,
                    onScaleUpdate: (details) => setState(() {
                      _camOffset += details.focalPointDelta;
                      _camScale =
                          (_scaleAtGestureStart * details.scale).clamp(0.55, 2.6);
                    }),
                    onScaleEnd: (_) => _persistLibrary(),
                    child: FacecamFrame(
                      shape: _shape,
                      size: 132 * _camScale,
                      borderWidth: _borderWidth,
                      borderColor: _borderColor,
                      shadowColor: _shadowColor,
                      tagLabel: _showLiveTag ? '● LIVE' : null,
                      child: _facecam.isActive
                          ? RTCVideoView(
                              _facecam.renderer,
                              mirror: _facecam.isMirrored,
                              objectFit:
                                  RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                            )
                          : null,
                    ),
                  ),
                ),
              ),

            // Layer 3: TikTok Live Safe-Area Guide (NEVER shown in Clean Feed Mode)
            if (!_cleanMode && _safeArea)
              const Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(painter: _SafeAreaGuide()),
                ),
              ),

            // Layer 4: Top Telemetry Strip & Bottom Control Dock (NEVER shown in Clean Mode)
            if (!_cleanMode) _buildTelemetryStrip(t),
            if (!_cleanMode) _buildControlDock(),

            // Hidden Clean-Mode exit zone (long-press top-right or 3-finger tap anywhere)
            if (_cleanMode)
              Positioned(
                top: 0,
                right: 0,
                width: 64,
                height: 64,
                child: Semantics(
                  label: 'Long press to exit clean feed mode',
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onLongPress: () => setState(() => _cleanMode = false),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTelemetryStrip(TelemetryDto t) {
    final isLive = _liveTelemetry != null;
    final fpsLabel = isLive
        ? '● LIVE ${t.encodeFps.toStringAsFixed(0)} FPS'
        : (_hasHost ? _statusText : 'PREVIEW');
    final rtt = _client?.latestRttMs ?? t.rttMs;
    final isHw = t.encoderBadge.contains('HW');
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: RepaintBoundary(
        child: SafeArea(
          bottom: false,
          child: Container(
            decoration: const BoxDecoration(
              color: BrutalColors.ink,
              border:
                  Border(bottom: BorderSide(color: BrutalColors.yellow, width: 3)),
            ),
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop(),
                    child: const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: Icon(Icons.arrow_back,
                          color: BrutalColors.yellow, size: 22),
                    ),
                  ),
                  BrutalBadge(
                    label: fpsLabel,
                    color: isLive ? BrutalColors.mint : BrutalColors.yellow,
                    small: true,
                  ),
                  const SizedBox(width: 6),
                  BrutalBadge(
                      label: '$rtt MS', color: BrutalColors.blue, small: true),
                  const SizedBox(width: 6),
                  BrutalBadge(
                    label: '${(t.bitrateKbps / 1000).toStringAsFixed(1)} MBPS',
                    small: true,
                  ),
                  const SizedBox(width: 6),
                  BrutalBadge(
                    label: t.encoderBadge,
                    color: isHw ? BrutalColors.mint : BrutalColors.orange,
                    small: true,
                  ),
                  const SizedBox(width: 6),
                  BrutalBadge(
                    label: 'CPU ${t.cpuPercent.toStringAsFixed(0)}%',
                    small: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildControlDock() {
    return Positioned(
      left: 12,
      right: 12,
      bottom: 12,
      child: RepaintBoundary(
        child: SafeArea(
          top: false,
          child: BrutalCard(
            color: BrutalColors.paper,
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                BrutalToggle(
                  value: _remoteMode,
                  onLabel: 'REMOTE MODE',
                  offLabel: 'STREAM LOCK',
                  onChanged: (value) => setState(() => _remoteMode = value),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    BrutalButton(
                      label: _camOn ? 'CAM OFF' : 'CAM ON',
                      icon: _camOn ? Icons.videocam_off : Icons.videocam,
                      small: true,
                      variant: _camOn ? BrutalVariant.danger : BrutalVariant.mint,
                      onPressed: _toggleCamera,
                    ),
                    BrutalButton(
                      label: 'CAM STUDIO',
                      icon: Icons.face,
                      small: true,
                      variant:
                          _camOn ? BrutalVariant.primary : BrutalVariant.ghost,
                      onPressed: _openCamStudio,
                    ),
                    BrutalButton(
                      label: _facecam.isTorchOn ? 'FLASH ON' : 'FLASH',
                      icon: _facecam.isTorchOn ? Icons.flash_on : Icons.flash_off,
                      small: true,
                      variant: _facecam.isTorchOn
                          ? BrutalVariant.primary
                          : BrutalVariant.ghost,
                      onPressed: _toggleTorch,
                    ),
                    BrutalButton(
                      label: 'PRESETS',
                      icon: Icons.bookmarks,
                      small: true,
                      variant: BrutalVariant.primary,
                      onPressed: _openPresets,
                    ),
                    BrutalButton(
                      label: 'AUDIO',
                      icon: Icons.audiotrack,
                      small: true,
                      variant: BrutalVariant.mint,
                      onPressed: _openAudio,
                    ),
                    BrutalButton(
                      label: 'STREAM',
                      icon: Icons.tune,
                      small: true,
                      variant: BrutalVariant.ghost,
                      onPressed: _openQuality,
                    ),
                    BrutalButton(
                      label: 'CLEAN',
                      icon: Icons.visibility_off,
                      small: true,
                      variant: BrutalVariant.blue,
                      onPressed: () {
                        setState(() => _cleanMode = true);
                        _hint(
                            'Clean Feed ON — 3-finger tap or long-press top-right to exit');
                      },
                    ),
                  ],
                ),
                if (_remoteMode) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final key in ['ESC', 'TAB', 'ALT+TAB', '⌘', 'F11'])
                        BrutalButton(
                          label: key,
                          small: true,
                          variant: BrutalVariant.blue,
                          onPressed: () => _hint('$key: FASE 2'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Transparent dashed guide for TikTok HUD zones (edit mode only).
class _SafeAreaGuide extends CustomPainter {
  const _SafeAreaGuide();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = BrutalColors.magenta.withValues(alpha: 0.85)
      ..strokeWidth = 2;
    final zones = [
      Rect.fromLTWH(0, 0, size.width, size.height * 0.12),
      Rect.fromLTWH(0, size.height * 0.68, size.width, size.height * 0.32),
      Rect.fromLTWH(
        size.width * 0.85,
        size.height * 0.55,
        size.width * 0.15,
        size.height * 0.15,
      ),
    ];
    for (final zone in zones) {
      _dashedRect(canvas, zone, paint);
    }
  }

  void _dashedRect(Canvas canvas, Rect rect, Paint paint) {
    const dash = 10.0;
    const gap = 6.0;
    for (final edge in [
      (rect.topLeft, rect.topRight),
      (rect.bottomLeft, rect.bottomRight),
      (rect.topLeft, rect.bottomLeft),
      (rect.topRight, rect.bottomRight),
    ]) {
      final start = edge.$1;
      final end = edge.$2;
      final length = (end - start).distance;
      if (length == 0) continue;
      final direction = Offset(end.dx - start.dx, end.dy - start.dy) / length;
      for (var d = 0.0; d < length; d += dash + gap) {
        canvas.drawLine(
          start + direction * d,
          start + direction * (d + dash).clamp(0, length),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
