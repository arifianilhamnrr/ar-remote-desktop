import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/ios_system_bridge.dart';
import '../../core/rust_bridge.dart';
import '../../core/webrtc_client.dart';
import '../../src/bridge/generated/api.dart' show TelemetryDto;
import '../../theme/brutal_tokens.dart';
import '../../theme/brutal_widgets.dart';
import '../chat/live_chat_service.dart';
import '../facecam/facecam_controller.dart';
import '../facecam/facecam_shapes.dart';
import '../facecam/studio_preset.dart';
import '../remote/remote_control_kit.dart';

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
    this.hostIps = const <String>[],
    this.hostPort = 7878,
    this.sessionToken,
    this.enableLiveCamera = true,
    this.presetStore,
    this.debugInputSink,
  });

  final TelemetryDto telemetry;
  final String? hostName;
  final String? hostIp;
  final List<String> hostIps;
  final int hostPort;
  final String? sessionToken;
  final bool enableLiveCamera;
  final StudioPresetStore? presetStore;
  final RemoteInputSink? debugInputSink;

  @override
  State<StageScreen> createState() => _StageScreenState();
}

class _StageScreenState extends State<StageScreen> {
  static const double _baseCamSize = 132.0;
  static const double _minCamScale = 0.50;
  static const double _maxCamScale = 2.50;
  static const double _minScreenScale = 0.40;
  static const double _maxScreenScale = 2.50;
  static const double _minSplitRatio = 0.25;
  static const double _maxSplitRatio = 0.75;
  static const double _minChatWidth = 0.40;
  static const double _maxChatWidth = 0.96;
  static const double _minChatHeight = 0.16;
  static const double _maxChatHeight = 0.60;

  bool _cleanMode = false;
  bool _remoteMode = false;
  RemotePointerMode _pointerMode = RemotePointerMode.touchpad;
  double _pointerSensitivity = 1.4;
  bool _dragLocked = false;
  bool _trackpadOpen = false;
  bool _keyboardOpen = false;
  bool _quickKeysOpen = false;
  bool _hostInputEnabled = true;
  bool _hostAccessibilityGranted = true;
  String _hostOs = 'macos';
  Timer? _pulseTimer;
  Timer? _pinchHudTimer;
  Timer? _persistDebounce;
  bool _persistDirty = false;
  DateTime? _ignoreRemoteZoomUntil;
  late final ValueNotifier<TelemetryDto?> _telemetryNotifier;
  late final ValueNotifier<String> _statusNotifier;
  final ValueNotifier<RemoteClickPulse?> _clickPulseNotifier =
      ValueNotifier<RemoteClickPulse?>(null);
  final ValueNotifier<double?> _pinchHudNotifier = ValueNotifier<double?>(null);

  RemoteInputSink? get _activeInputSink => widget.debugInputSink ?? _client;
  bool get _isMacHost => _hostOs == 'macos' || _hostOs == 'mac_os';
  /// Default OFF so connecting to the laptop never turns on the iPhone camera automatically.
  bool _camOn = false;
  bool _safeArea = false;
  bool _muted = false;
  bool _showLiveTag = true;
  double _gameVolume = 0.85;
  double _micGain = 0.85;
  bool _micGainSettable = false;

  /// Host-side pre-encode Zoom & smooth Follow-Cursor state (synced live with
  /// laptop `Ctrl +` / `Ctrl -` / `Ctrl 0` hotkeys & Host GUI).
  double _hostZoom = 1.0;
  bool _hostFollowCursor = true;
  int _hostBitrateKbps = 4000;

  /// Canvas layout, Screen Mirror & Split Webcam viewport transforms (saved inside Presets).
  StageLayoutMode _layoutMode = StageLayoutMode.floating;
  double _splitRatio = 0.50;
  double _screenScale = 1.0;
  double _screenOffsetX = 0.0;
  double _screenOffsetY = 0.0;
  bool _screenCover = false;
  int _screenQuarterTurns = 0;
  int _camQuarterTurns = 0;
  double _camPaneScale = 1.0;
  double _camPaneOffsetX = 0.0;
  double _camPaneOffsetY = 0.0;
  bool _camPaneCover = true;
  StageOrientationLock _orientationLock = StageOrientationLock.auto;
  FacecamBgMode _bgMode = FacecamBgMode.off;

  /// Live Chat Overlay state (YouTube Live, Twitch, TikFinity / Chat Widget URL).
  final LiveChatController _chat = LiveChatController();
  bool _chatOverlayEnabled = false;
  bool _chatShowInClean = false;
  bool _chatInteractive = false;
  String _chatUrl = '';
  double _chatWidthFrac = 0.72;
  double _chatHeightFrac = 0.28;
  double _chatPosX = 0.04;
  double _chatPosY = 0.62;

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
    _telemetryNotifier = ValueNotifier<TelemetryDto?>(null);
    _statusNotifier = ValueNotifier<String>('PREVIEW MODE');
    _presetStore = widget.presetStore ?? StudioPresetStore();
    _chat.onUpdated = () {
      if (mounted) setState(() {});
    };
    IosSystemBridge.setWakelock(true);
    _initAudioAndPresets();
    if (_hasHost) {
      _connect();
    }
  }

  Future<void> _initAudioAndPresets() async {
    // Only touch iOS AVAudioSession when connecting to a live host so offline
    // Studio Preview opens instantly without blocking audio routing.
    final audioFuture = _hasHost
        ? IosSystemBridge.configureReplayKitAudio()
        : Future<bool>.value(false);
    final libraryFuture = _presetStore.load();
    final audioOk = await audioFuture;
    final micStatus = _hasHost
        ? await IosSystemBridge.getMicGainStatus()
        : const MicGainStatus(settable: false, gain: 0.85);
    final library = await libraryFuture;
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
    if (_hasHost && _micGainSettable) {
      await IosSystemBridge.setMicGain(_micGain);
    }
    _applyOrientationLock();
  }

  void _applyOrientationLock() {
    switch (_orientationLock) {
      case StageOrientationLock.auto:
        SystemChrome.setPreferredOrientations(const []);
      case StageOrientationLock.portrait:
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
        ]);
      case StageOrientationLock.landscape:
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
    }
  }

  Size _camFrameSize([double? scaleOverride]) {
    final scale = scaleOverride ?? _camScale;
    final w = _baseCamSize * scale;
    final ratio = _shape == FacecamShape.verticalCard ? 0.75 : 1.0;
    return Size(w, w / ratio);
  }

  Offset _clampCamOffset(Offset offset, Size viewport, [double? scaleOverride]) {
    final frame = _camFrameSize(scaleOverride);
    final maxX = (viewport.width - frame.width).clamp(0.0, double.infinity);
    final maxY = (viewport.height - frame.height).clamp(0.0, double.infinity);
    return Offset(
      offset.dx.clamp(0.0, maxX),
      offset.dy.clamp(0.0, maxY),
    );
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
      screenScale: _screenScale,
      screenOffsetX: _screenOffsetX,
      screenOffsetY: _screenOffsetY,
      screenCover: _screenCover,
      layoutMode: _layoutMode,
      splitRatio: _splitRatio,
      screenQuarterTurns: _screenQuarterTurns,
      camQuarterTurns: _camQuarterTurns,
      camPaneScale: _camPaneScale,
      camPaneOffsetX: _camPaneOffsetX,
      camPaneOffsetY: _camPaneOffsetY,
      camPaneCover: _camPaneCover,
      orientationLock: _orientationLock,
      bgMode: _bgMode,
      chatUrl: _chatUrl,
      chatShowInClean: _chatShowInClean,
      chatWidthFrac: _chatWidthFrac,
      chatHeightFrac: _chatHeightFrac,
      chatPosX: _chatPosX,
      chatPosY: _chatPosY,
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
    _screenScale = preset.screenScale;
    _screenOffsetX = preset.screenOffsetX;
    _screenOffsetY = preset.screenOffsetY;
    _screenCover = preset.screenCover;
    _layoutMode = preset.layoutMode;
    _splitRatio = preset.splitRatio;
    _screenQuarterTurns = preset.screenQuarterTurns;
    _camQuarterTurns = preset.camQuarterTurns;
    _camPaneScale = preset.camPaneScale;
    _camPaneOffsetX = preset.camPaneOffsetX;
    _camPaneOffsetY = preset.camPaneOffsetY;
    _camPaneCover = preset.camPaneCover;
    _orientationLock = preset.orientationLock;
    _bgMode = preset.bgMode;
    _chatUrl = preset.chatUrl;
    _chatShowInClean = preset.chatShowInClean;
    _chatWidthFrac = preset.chatWidthFrac;
    _chatHeightFrac = preset.chatHeightFrac;
    _chatPosX = preset.chatPosX;
    _chatPosY = preset.chatPosY;
    _facecam.configurePreferences(
      frontCamera: preset.frontCamera,
      mirrored: preset.mirrored,
      torchLevel: preset.torchLevel,
      bgMode: preset.bgMode,
    );
  }

  Future<void> _applyPreset(StudioPreset preset) async {
    setState(() {
      _activePresetId = preset.id;
      _applyPresetStateOnly(preset);
    });
    _applyOrientationLock();
    if (_camOn && widget.enableLiveCamera) {
      await _facecam.switchCamera(toFront: preset.frontCamera);
      await _facecam.setBackgroundMode(preset.bgMode);
    }
    _client?.setAudioMuted(_muted);
    await _client?.setAudioVolume(_gameVolume);
    if (_micGainSettable) {
      await IosSystemBridge.setMicGain(_micGain);
    }
    await _persistLibrary();
    if (mounted) setState(() {});
  }

  Future<void> _writePresetLibraryNow() async {
    _persistDirty = false;
    final last = _captureCurrentPreset(id: 'last-session', name: 'LAST SESSION');
    await _presetStore.save(StudioPresetLibrary(presets: _presets, lastUsed: last));
  }

  /// Debounced preset persistence so dragging sliders never hammers flash I/O
  /// on every 60Hz frame. Pass `immediate: true` for explicit preset save/delete.
  Future<void> _persistLibrary({bool immediate = false}) async {
    _persistDebounce?.cancel();
    if (immediate) {
      _persistDebounce = null;
      await _writePresetLibraryNow();
      return;
    }
    _persistDirty = true;
    _persistDebounce = Timer(const Duration(milliseconds: 400), () {
      _persistDebounce = null;
      if (mounted && _persistDirty) {
        _writePresetLibraryNow();
      }
    });
  }

  Future<void> _connect() async {
    _statusNotifier.value = 'CONNECTING...';
    setState(() {
      _connectionError = null;
    });
    final client = WebrtcClient(
      hostIp: widget.hostIp!,
      hostIps: widget.hostIps,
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
        // Isolated ValueNotifier update: NEVER triggers a full StageScreen rebuild!
        if (mounted) {
          if (dto.bitrateKbps > 0) {
            _hostBitrateKbps = dto.bitrateKbps;
          }
          _telemetryNotifier.value = dto;
        }
      },
      onStatusChanged: (status) {
        if (mounted) {
          _statusNotifier.value = status;
        }
      },
      onViewportChanged: (zoom, followCursor) {
        if (mounted) {
          final ignoreZoom = _ignoreRemoteZoomUntil != null &&
              DateTime.now().isBefore(_ignoreRemoteZoomUntil!);
          final nextZoom = ignoreZoom ? _hostZoom : zoom;
          if ((nextZoom - _hostZoom).abs() > 0.01 ||
              followCursor != _hostFollowCursor) {
            setState(() {
              _hostZoom = nextZoom;
              _hostFollowCursor = followCursor;
            });
          }
        }
      },
      onInputStatusChanged: ({
        required bool enabled,
        required bool accessibilityGranted,
        required String hostOs,
      }) {
        if (mounted &&
            (enabled != _hostInputEnabled ||
                accessibilityGranted != _hostAccessibilityGranted ||
                hostOs != _hostOs)) {
          setState(() {
            _hostInputEnabled = enabled;
            _hostAccessibilityGranted = accessibilityGranted;
            _hostOs = hostOs;
          });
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
        _statusNotifier.value = 'CONNECT FAILED';
        setState(() {
          _client = null;
          _connectionError = '$error';
        });
      }
    }
  }

  @override
  void dispose() {
    _pulseTimer?.cancel();
    _pinchHudTimer?.cancel();
    _persistDebounce?.cancel();
    if (_persistDirty) {
      _writePresetLibraryNow();
    }
    if (_dragLocked) {
      _activeInputSink?.sendMouseButton('left', down: false);
    }
    _telemetryNotifier.dispose();
    _statusNotifier.dispose();
    _clickPulseNotifier.dispose();
    _pinchHudNotifier.dispose();
    SystemChrome.setPreferredOrientations(const []);
    IosSystemBridge.stopMicMeter();
    IosSystemBridge.setWakelock(false);
    _chat.dispose();
    _client?.dispose();
    _facecam.dispose();
    super.dispose();
  }

  void _setRemoteMode(bool enabled) {
    if (!enabled && _dragLocked) {
      _activeInputSink?.sendMouseButton('left', down: false);
    }
    setState(() {
      _remoteMode = enabled;
      if (!enabled) {
        _dragLocked = false;
        _trackpadOpen = false;
        _keyboardOpen = false;
        _quickKeysOpen = false;
      }
    });
    if (enabled && !_hostAccessibilityGranted) {
      _hint(
        _isMacHost
            ? 'Aktifkan izin Accessibility di Mac (System Settings -> Privacy -> Accessibility).'
            : 'Aktifkan izin remote input (/dev/uinput) di laptop Host.',
      );
    }
  }

  void _toggleDragLock() {
    final next = !_dragLocked;
    setState(() => _dragLocked = next);
    _activeInputSink?.sendMouseButton('left', down: next);
    HapticFeedback.lightImpact();
  }

  void _cyclePointerSensitivity() {
    const steps = <double>[0.8, 1.4, 2.0, 2.8];
    final idx = steps.indexWhere((s) => (s - _pointerSensitivity).abs() < 0.05);
    final next = steps[(idx + 1) % steps.length];
    setState(() => _pointerSensitivity = next);
  }

  void _triggerClickPulse(RemoteClickPulse pulse) {
    _pulseTimer?.cancel();
    if (!mounted) return;
    _clickPulseNotifier.value = pulse;
    _pulseTimer = Timer(const Duration(milliseconds: 220), () {
      if (mounted) _clickPulseNotifier.value = null;
    });
  }

  void _adjustHostZoomBy(double delta) {
    final nextZoom = delta == 0
        ? 1.0
        : (_hostZoom + delta).clamp(1.0, 4.0);
    final follow = nextZoom > 1.01 ? true : _hostFollowCursor;
    setState(() {
      _hostZoom = nextZoom;
      _hostFollowCursor = follow;
    });
    _client?.setHostViewport(zoom: nextZoom, followCursor: follow);
  }

  void _handlePinchZoom(double zoom, {required bool active}) {
    final clamped = zoom <= 1.03 ? 1.0 : zoom.clamp(1.0, 4.0);
    final follow = clamped > 1.01 ? true : _hostFollowCursor;
    _ignoreRemoteZoomUntil = DateTime.now()
        .add(Duration(milliseconds: active ? 450 : 300));
    _pinchHudTimer?.cancel();
    _hostZoom = clamped;
    _hostFollowCursor = follow;
    _pinchHudNotifier.value = clamped;
    _client?.setHostViewport(zoom: clamped, followCursor: follow);
    if (!active) {
      if (mounted) setState(() {});
      _pinchHudTimer = Timer(const Duration(milliseconds: 520), () {
        if (mounted) _pinchHudNotifier.value = null;
      });
    }
  }

  void _enterRemoteCleanMode() {
    FocusScope.of(context).unfocus();
    setState(() {
      _cleanMode = true;
      _trackpadOpen = false;
      _keyboardOpen = false;
      _quickKeysOpen = false;
    });
    _hint(
      'Remote Clean ON — tap 3 jari / double-tap pojok kanan atas untuk keluar',
    );
  }

  void _exitCleanMode() {
    if (!_cleanMode) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    setState(() => _cleanMode = false);
  }

  void _showAccessibilityHelp() {
    showBrutalSheet<void>(
      context: context,
      maxHeightFraction: 0.48,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              !_hostInputEnabled
                  ? 'INPUT REMOTE DIBLOKIR DI HOST'
                  : 'AKTIFKAN IZIN REMOTE CONTROL',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 10),
            Text(
              !_hostInputEnabled
                  ? 'Kill-Switch input di laptop sedang aktif. Tekan "AKTIFKAN KEMBALI INPUT REMOTE" di jendela AR Remote Desktop Host (atau tekan Ctrl+Shift+Opt+K di Mac).'
                  : (_isMacHost
                      ? '1. Di Mac buka AR Remote Desktop Host -> klik tombol "BUKA IZIN ACCESSIBILITY".\n2. Nyalakan toggle untuk AR Remote Desktop Host di System Settings -> Privacy & Security -> Accessibility.\n3. Izin langsung aktif otomatis dalam 1 detik tanpa perlu reconnect!'
                      : 'Di Linux (Hyprland/Wayland), pastikan user termasuk grup `input` atau `/dev/uinput` dapat ditulis.'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            BrutalButton(
              label: 'MENGERTI',
              variant: BrutalVariant.mint,
              expanded: true,
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
    );
  }

  void _hint(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          text,
          style: BrutalTokens.mono.copyWith(
            color: BrutalColors.stageText,
            fontSize: 12,
          ),
        ),
        backgroundColor: BrutalColors.stageRaised,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 2200),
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
      maxHeightFraction: 0.56,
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
                scrollable: true,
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
                                '${preset.layoutMode.shortTag} • ${preset.shape.label} • SCR ${(preset.screenScale * 100).round()}% (${preset.screenQuarterTurns * 90}°) • VOL ${(preset.gameVolume * 100).round()}%',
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
                          label: '',
                          icon: Icons.refresh,
                          small: true,
                          variant: BrutalVariant.ghost,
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
                            label: '',
                            icon: Icons.delete_outline,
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

  String _signedPct(double v) {
    final pct = (v * 100).round();
    return pct > 0 ? '+$pct%' : '$pct%';
  }

  Widget _buildLayoutControls(void Function(VoidCallback) update) {
    final isSplit = _layoutMode != StageLayoutMode.floating;
    final splitNorm =
        ((_splitRatio - _minSplitRatio) / (_maxSplitRatio - _minSplitRatio))
            .clamp(0.0, 1.0);
    final firstPct = (_splitRatio * 100).round();
    final secondPct = 100 - firstPct;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('LAYOUT KANVAS (SCREEN + WEBCAM)',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final mode in StageLayoutMode.values)
              BrutalButton(
                label: mode.label,
                small: true,
                variant: mode == _layoutMode
                    ? BrutalVariant.primary
                    : BrutalVariant.ghost,
                onPressed: () => update(() => _layoutMode = mode),
              ),
          ],
        ),
        if (isSplit) ...[
          const SizedBox(height: 12),
          BrutalSlider(
            label: 'RASIO SPLIT',
            valueLabel: '$firstPct% / $secondPct%',
            value: splitNorm,
            color: BrutalColors.yellow,
            onChanged: (v) => update(() {
              _splitRatio =
                  _minSplitRatio + v * (_maxSplitRatio - _minSplitRatio);
            }),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in <(String, double)>[
                ('40 / 60', 0.40),
                ('50 / 50', 0.50),
                ('60 / 40', 0.60),
              ])
                BrutalButton(
                  label: preset.$1,
                  small: true,
                  variant: (_splitRatio - preset.$2).abs() < 0.02
                      ? BrutalVariant.mint
                      : BrutalVariant.ghost,
                  onPressed: () => update(() => _splitRatio = preset.$2),
                ),
              BrutalButton(
                label: 'TUKAR POSISI',
                icon: Icons.swap_vert,
                small: true,
                variant: BrutalVariant.ghost,
                onPressed: () => update(() {
                  _layoutMode = _layoutMode == StageLayoutMode.splitGameFirst
                      ? StageLayoutMode.splitCamFirst
                      : StageLayoutMode.splitGameFirst;
                }),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildRotationControls({
    required String title,
    required int quarterTurns,
    required ValueChanged<int> onChanged,
  }) {
    final normalized = quarterTurns % 4;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            BrutalBadge(
              label: '${normalized * 90}°',
              color: normalized == 0
                  ? BrutalColors.paperAlt
                  : BrutalColors.yellow,
              small: true,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (var turns = 0; turns < 4; turns++)
              BrutalButton(
                label: '${turns * 90}°',
                small: true,
                variant: normalized == turns
                    ? BrutalVariant.primary
                    : BrutalVariant.ghost,
                onPressed: () => onChanged(turns),
              ),
            BrutalButton(
              label: '+90 DEG',
              icon: Icons.rotate_right,
              small: true,
              variant: BrutalVariant.ghost,
              onPressed: () => onChanged((normalized + 1) % 4),
            ),
          ],
        ),
      ],
    );
  }

  void _openScreenStudio() {
    showBrutalSheet<void>(
      context: context,
      scrim: false,
      maxHeightFraction: 0.52,
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          void update(VoidCallback fn) {
            setState(fn);
            setSheetState(() {});
            _persistLibrary();
          }

          final scaleNorm = ((_screenScale - _minScreenScale) /
                  (_maxScreenScale - _minScreenScale))
              .clamp(0.0, 1.0);
          final xNorm = ((_screenOffsetX + 1.0) / 2.0).clamp(0.0, 1.0);
          final yNorm = ((_screenOffsetY + 1.0) / 2.0).clamp(0.0, 1.0);

          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('SCREEN MIRROR',
                        style: Theme.of(context).textTheme.titleLarge),
                    BrutalBadge(
                      label:
                          '${_layoutMode.shortTag} • ${(_screenScale * 100).round()}% • ${_screenQuarterTurns * 90}°',
                      color: BrutalColors.blue,
                      small: true,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                BrutalCard(
                  color: BrutalColors.paperAlt,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('HOST ZOOM (FOLLOW CURSOR)',
                              style: Theme.of(context).textTheme.titleMedium),
                          BrutalBadge(
                            label: '${_formatZoom(_hostZoom)}×',
                            color: _hostZoom > 1.01
                                ? BrutalColors.yellow
                                : BrutalColors.paper,
                            small: true,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final z in const [1.0, 1.5, 2.0, 3.0, 4.0])
                            BrutalButton(
                              label: '${_formatZoom(z)}×',
                              small: true,
                              variant: (_hostZoom - z).abs() < 0.05
                                  ? BrutalVariant.primary
                                  : BrutalVariant.ghost,
                              onPressed: () {
                                final follow = z > 1.01 ? true : _hostFollowCursor;
                                setState(() {
                                  _hostZoom = z;
                                  _hostFollowCursor = follow;
                                });
                                setSheetState(() {});
                                _client?.setHostViewport(
                                  zoom: z,
                                  followCursor: follow,
                                );
                              },
                            ),
                          BrutalButton(
                            label: _hostFollowCursor ? 'FOLLOW: ON' : 'FOLLOW: OFF',
                            small: true,
                            variant: _hostFollowCursor
                                ? BrutalVariant.mint
                                : BrutalVariant.danger,
                            onPressed: () {
                              final nextFollow = !_hostFollowCursor;
                              setState(() => _hostFollowCursor = nextFollow);
                              setSheetState(() {});
                              _client?.setHostViewport(
                                zoom: _hostZoom,
                                followCursor: nextFollow,
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Crop tajam langsung di laptop sebelum encode (bukan zoom pecah). Shortcut laptop: Ctrl + / Ctrl - / Ctrl 0 • Ctrl+Opt/Alt+F.',
                        style: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(fontSize: 11),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                BrutalCard(
                  color: BrutalColors.paperAlt,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('BITRATE STREAM (LIVE)',
                              style: Theme.of(context).textTheme.titleMedium),
                          BrutalBadge(
                            label: '${(_hostBitrateKbps / 1000).toStringAsFixed(1)} MBPS',
                            color: BrutalColors.blue,
                            small: true,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final kbps in const [
                            2500,
                            4000,
                            6000,
                            8000,
                            12000,
                            16000,
                            20000,
                          ])
                            BrutalButton(
                              label: kbps % 1000 == 0
                                  ? '${kbps ~/ 1000}M'
                                  : '${(kbps / 1000).toStringAsFixed(1)}M',
                              small: true,
                              variant: _hostBitrateKbps == kbps
                                  ? BrutalVariant.primary
                                  : BrutalVariant.ghost,
                              onPressed: () {
                                setState(() => _hostBitrateKbps = kbps);
                                setSheetState(() {});
                                _client?.setHostBitrate(kbps);
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Naikkan ke 8M–20M untuk ketajaman maksimal via Wi-Fi 5GHz atau kabel USB (langsung berubah tanpa putus koneksi).',
                        style: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(fontSize: 11),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                _buildLayoutControls(update),
                const SizedBox(height: 16),
                _buildRotationControls(
                  title: 'ROTASI SCREEN',
                  quarterTurns: _screenQuarterTurns,
                  onChanged: (turns) =>
                      update(() => _screenQuarterTurns = turns),
                ),
                const SizedBox(height: 16),
                Text('ORIENTASI LAYAR HP',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final lock in StageOrientationLock.values)
                      BrutalButton(
                        label: lock.label,
                        small: true,
                        variant: lock == _orientationLock
                            ? BrutalVariant.primary
                            : BrutalVariant.ghost,
                        onPressed: () => update(() {
                          _orientationLock = lock;
                          _applyOrientationLock();
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Text('PRESET CEPAT SCREEN',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    BrutalButton(
                      label: 'CENTER FIT',
                      small: true,
                      variant: (!_screenCover &&
                              _screenScale == 1.0 &&
                              _screenOffsetX == 0.0 &&
                              _screenOffsetY == 0.0)
                          ? BrutalVariant.primary
                          : BrutalVariant.ghost,
                      onPressed: () => update(() {
                        _screenScale = 1.0;
                        _screenOffsetX = 0.0;
                        _screenOffsetY = 0.0;
                        _screenCover = false;
                      }),
                    ),
                    BrutalButton(
                      label: 'TOP HALF 9:16',
                      small: true,
                      variant: BrutalVariant.blue,
                      onPressed: () => update(() {
                        _layoutMode = StageLayoutMode.floating;
                        _screenScale = 1.0;
                        _screenOffsetX = 0.0;
                        _screenOffsetY = -0.42;
                        _screenCover = false;
                      }),
                    ),
                    BrutalButton(
                      label: 'ZOOM 1.5×',
                      small: true,
                      variant: BrutalVariant.ghost,
                      onPressed: () => update(() {
                        _screenScale = 1.5;
                        _screenOffsetX = 0.0;
                        _screenOffsetY = -0.15;
                        _screenCover = false;
                      }),
                    ),
                    BrutalButton(
                      label: 'RESET',
                      small: true,
                      variant: BrutalVariant.danger,
                      onPressed: () => update(() {
                        _screenScale = 1.0;
                        _screenOffsetX = 0.0;
                        _screenOffsetY = 0.0;
                        _screenCover = false;
                        _screenQuarterTurns = 0;
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                BrutalToggle(
                  value: _screenCover,
                  offLabel: 'FIT (UTUH)',
                  onLabel: 'FILL (PENUH)',
                  onChanged: (value) => update(() => _screenCover = value),
                ),
                const SizedBox(height: 16),
                BrutalSlider(
                  label: 'SCREEN SIZE / ZOOM',
                  valueLabel: '${(_screenScale * 100).round()}%',
                  value: scaleNorm,
                  color: BrutalColors.blue,
                  onChanged: (v) => update(() {
                    _screenScale = _minScreenScale +
                        v * (_maxScreenScale - _minScreenScale);
                  }),
                ),
                const SizedBox(height: 14),
                BrutalSlider(
                  label: 'POSISI X (KIRI ↔ KANAN)',
                  valueLabel: _signedPct(_screenOffsetX),
                  value: xNorm,
                  color: BrutalColors.yellow,
                  onChanged: (v) => update(() {
                    _screenOffsetX = (v * 2.0) - 1.0;
                  }),
                ),
                const SizedBox(height: 14),
                BrutalSlider(
                  label: 'POSISI Y (ATAS ↔ BAWAH)',
                  valueLabel: _signedPct(_screenOffsetY),
                  value: yNorm,
                  color: BrutalColors.mint,
                  onChanged: (v) => update(() {
                    _screenOffsetY = (v * 2.0) - 1.0;
                  }),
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

  void _openCamStudio() {
    showBrutalSheet<void>(
      context: context,
      scrim: false,
      maxHeightFraction: 0.52,
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          void update(VoidCallback fn) {
            setState(fn);
            setSheetState(() {});
            _persistLibrary();
          }

          final isSplit = _layoutMode != StageLayoutMode.floating;
          final mq = MediaQuery.of(context);
          final viewport = mq.size;
          final frame = _camFrameSize();
          final maxX = (viewport.width - frame.width).clamp(1.0, double.infinity);
          final maxY = (viewport.height - frame.height).clamp(1.0, double.infinity);
          final camScaleNorm =
              ((_camScale - _minCamScale) / (_maxCamScale - _minCamScale))
                  .clamp(0.0, 1.0);
          final camXNorm = (_camOffset.dx / maxX).clamp(0.0, 1.0);
          final camYNorm = (_camOffset.dy / maxY).clamp(0.0, 1.0);
          final topSafe = mq.padding.top + 56.0;

          final paneScaleNorm = ((_camPaneScale - _minScreenScale) /
                  (_maxScreenScale - _minScreenScale))
              .clamp(0.0, 1.0);
          final paneXNorm = ((_camPaneOffsetX + 1.0) / 2.0).clamp(0.0, 1.0);
          final paneYNorm = ((_camPaneOffsetY + 1.0) / 2.0).clamp(0.0, 1.0);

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
                BrutalCard(
                  color: BrutalColors.paperAlt,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('HOST ZOOM (FOLLOW CURSOR)',
                              style: Theme.of(context).textTheme.titleMedium),
                          BrutalBadge(
                            label: '${_formatZoom(_hostZoom)}×',
                            color: _hostZoom > 1.01
                                ? BrutalColors.yellow
                                : BrutalColors.paper,
                            small: true,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final z in const [1.0, 1.5, 2.0, 3.0, 4.0])
                            BrutalButton(
                              label: '${_formatZoom(z)}×',
                              small: true,
                              variant: (_hostZoom - z).abs() < 0.05
                                  ? BrutalVariant.primary
                                  : BrutalVariant.ghost,
                              onPressed: () {
                                final follow = z > 1.01 ? true : _hostFollowCursor;
                                setState(() {
                                  _hostZoom = z;
                                  _hostFollowCursor = follow;
                                });
                                setSheetState(() {});
                                _client?.setHostViewport(
                                  zoom: z,
                                  followCursor: follow,
                                );
                              },
                            ),
                          BrutalButton(
                            label: _hostFollowCursor ? 'FOLLOW: ON' : 'FOLLOW: OFF',
                            small: true,
                            variant: _hostFollowCursor
                                ? BrutalVariant.mint
                                : BrutalVariant.danger,
                            onPressed: () {
                              final nextFollow = !_hostFollowCursor;
                              setState(() => _hostFollowCursor = nextFollow);
                              setSheetState(() {});
                              _client?.setHostViewport(
                                zoom: _hostZoom,
                                followCursor: nextFollow,
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Crop tajam langsung di laptop sebelum encode (bukan zoom pecah). Shortcut laptop: Ctrl + / Ctrl - / Ctrl 0 • Ctrl+Opt/Alt+F.',
                        style: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(fontSize: 11),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                BrutalCard(
                  color: BrutalColors.paperAlt,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('BITRATE STREAM (LIVE)',
                              style: Theme.of(context).textTheme.titleMedium),
                          BrutalBadge(
                            label: '${(_hostBitrateKbps / 1000).toStringAsFixed(1)} MBPS',
                            color: BrutalColors.blue,
                            small: true,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final kbps in const [
                            2500,
                            4000,
                            6000,
                            8000,
                            12000,
                            16000,
                            20000,
                          ])
                            BrutalButton(
                              label: kbps % 1000 == 0
                                  ? '${kbps ~/ 1000}M'
                                  : '${(kbps / 1000).toStringAsFixed(1)}M',
                              small: true,
                              variant: _hostBitrateKbps == kbps
                                  ? BrutalVariant.primary
                                  : BrutalVariant.ghost,
                              onPressed: () {
                                setState(() => _hostBitrateKbps = kbps);
                                setSheetState(() {});
                                _client?.setHostBitrate(kbps);
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Naikkan ke 8M–20M untuk ketajaman maksimal via Wi-Fi 5GHz atau kabel USB (langsung berubah tanpa putus koneksi).',
                        style: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(fontSize: 11),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                _buildLayoutControls(update),
                const SizedBox(height: 16),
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
                    valueLabel: '${(_facecam.torchLevel * 100).round()}%',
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
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('REMOVE BACKGROUND (AI)',
                        style: Theme.of(context).textTheme.titleMedium),
                    BrutalBadge(
                      label: _bgMode.label,
                      color: _bgMode == FacecamBgMode.off
                          ? BrutalColors.paperAlt
                          : BrutalColors.mint,
                      small: true,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final mode in FacecamBgMode.values)
                      BrutalButton(
                        label: mode.label,
                        small: true,
                        variant: mode == _bgMode
                            ? BrutalVariant.primary
                            : BrutalVariant.ghost,
                        onPressed: () async {
                          update(() {
                            _bgMode = mode;
                            // For transparent cutout in floating mode, strip opaque shadow/border
                            // automatically so the user silhouette floats directly over gameplay.
                            if (mode == FacecamBgMode.transparent && !isSplit) {
                              _borderWidth = 0;
                              _shadowColor = null;
                            }
                          });
                          if (widget.enableLiveCamera) {
                            await _facecam.setBackgroundMode(mode);
                            if (mounted) setState(() {});
                            setSheetState(() {});
                            if (_facecam.error != null) {
                              _hint(_facecam.error!);
                            }
                          }
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'CUTOUT menghapus latar belakang langsung di perangkat (Apple Vision di iOS / ML Kit di Android) jadi badan kamu tampil transparan di atas game.',
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontSize: 11.5),
                ),
                const SizedBox(height: 16),
                _buildRotationControls(
                  title: 'ROTASI WEBCAM',
                  quarterTurns: _camQuarterTurns,
                  onChanged: (turns) => update(() => _camQuarterTurns = turns),
                ),
                const SizedBox(height: 18),
                if (isSplit) ...[
                  Text('UKURAN & POSISI WEBCAM (SPLIT)',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 10),
                  BrutalToggle(
                    value: _camPaneCover,
                    offLabel: 'FIT (UTUH)',
                    onLabel: 'FILL (PENUH)',
                    onChanged: (value) => update(() => _camPaneCover = value),
                  ),
                  const SizedBox(height: 14),
                  BrutalSlider(
                    label: 'WEBCAM ZOOM',
                    valueLabel: '${(_camPaneScale * 100).round()}%',
                    value: paneScaleNorm,
                    color: BrutalColors.yellow,
                    onChanged: (v) => update(() {
                      _camPaneScale = _minScreenScale +
                          v * (_maxScreenScale - _minScreenScale);
                    }),
                  ),
                  const SizedBox(height: 12),
                  BrutalSlider(
                    label: 'POSISI X (KIRI ↔ KANAN)',
                    valueLabel: _signedPct(_camPaneOffsetX),
                    value: paneXNorm,
                    color: BrutalColors.blue,
                    onChanged: (v) => update(() {
                      _camPaneOffsetX = (v * 2.0) - 1.0;
                    }),
                  ),
                  const SizedBox(height: 12),
                  BrutalSlider(
                    label: 'POSISI Y (ATAS ↔ BAWAH)',
                    valueLabel: _signedPct(_camPaneOffsetY),
                    value: paneYNorm,
                    color: BrutalColors.mint,
                    onChanged: (v) => update(() {
                      _camPaneOffsetY = (v * 2.0) - 1.0;
                    }),
                  ),
                  const SizedBox(height: 10),
                  BrutalButton(
                    label: 'RESET POSISI & ROTASI WEBCAM',
                    small: true,
                    variant: BrutalVariant.danger,
                    onPressed: () => update(() {
                      _camPaneScale = 1.0;
                      _camPaneOffsetX = 0.0;
                      _camPaneOffsetY = 0.0;
                      _camPaneCover = true;
                      _camQuarterTurns = 0;
                    }),
                  ),
                ] else ...[
                  Text('UKURAN & POSISI WEBCAM',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 10),
                  BrutalSlider(
                    label: 'WEBCAM SIZE',
                    valueLabel: '${(_camScale * 100).round()}%',
                    value: camScaleNorm,
                    color: BrutalColors.yellow,
                    onChanged: (value) {
                      final nextScale =
                          _minCamScale + value * (_maxCamScale - _minCamScale);
                      update(() {
                        _camScale = nextScale;
                        _camOffset =
                            _clampCamOffset(_camOffset, viewport, nextScale);
                      });
                    },
                  ),
                  const SizedBox(height: 12),
                  BrutalSlider(
                    label: 'POSISI X (KIRI ↔ KANAN)',
                    valueLabel: '${(camXNorm * 100).round()}%',
                    value: camXNorm,
                    color: BrutalColors.blue,
                    onChanged: (value) => update(() {
                      _camOffset = _clampCamOffset(
                        Offset(value * maxX, _camOffset.dy),
                        viewport,
                      );
                    }),
                  ),
                  const SizedBox(height: 12),
                  BrutalSlider(
                    label: 'POSISI Y (ATAS ↔ BAWAH)',
                    valueLabel: '${(camYNorm * 100).round()}%',
                    value: camYNorm,
                    color: BrutalColors.mint,
                    onChanged: (value) => update(() {
                      _camOffset = _clampCamOffset(
                        Offset(_camOffset.dx, value * maxY),
                        viewport,
                      );
                    }),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      BrutalButton(
                        label: 'KIRI ATAS',
                        small: true,
                        variant: BrutalVariant.ghost,
                        onPressed: () => update(() {
                          _camOffset =
                              _clampCamOffset(Offset(14, topSafe), viewport);
                        }),
                      ),
                      BrutalButton(
                        label: 'KANAN ATAS',
                        small: true,
                        variant: BrutalVariant.ghost,
                        onPressed: () => update(() {
                          _camOffset = _clampCamOffset(
                              Offset(maxX - 14, topSafe), viewport);
                        }),
                      ),
                      BrutalButton(
                        label: 'KIRI BAWAH',
                        small: true,
                        variant: BrutalVariant.ghost,
                        onPressed: () => update(() {
                          _camOffset = _clampCamOffset(
                              Offset(14, maxY - 24), viewport);
                        }),
                      ),
                      BrutalButton(
                        label: 'KANAN BAWAH',
                        small: true,
                        variant: BrutalVariant.ghost,
                        onPressed: () => update(() {
                          _camOffset = _clampCamOffset(
                              Offset(maxX - 14, maxY - 24), viewport);
                        }),
                      ),
                    ],
                  ),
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
                          onPressed: () => update(() {
                            _shape = shape;
                            _camOffset = _clampCamOffset(_camOffset, viewport);
                          }),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 18),
                Text(isSplit ? 'GARIS PEMISAH (DIVIDER)' : 'BORDER',
                    style: Theme.of(context).textTheme.titleMedium),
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
                if (!isSplit) ...[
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
                ],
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
    var sheetOpen = true;
    final micSampleNotifier = ValueNotifier<MicLevelSample>(
      const MicLevelSample(level: 0.0, db: -60.0, active: false),
    );
    Timer? meterTimer;
    void Function(VoidCallback)? sheetSetState;

    // Start live AVAudioEngine VU meter and refresh hardware mic gain support.
    IosSystemBridge.startMicMeter().then((started) async {
      final status = await IosSystemBridge.getMicGainStatus();
      if (!sheetOpen) {
        await IosSystemBridge.stopMicMeter();
        return;
      }
      if (mounted) {
        setState(() {
          _micGainSettable = status.settable;
          if (status.settable) _micGain = status.gain;
        });
      }
      if (!started) {
        micSampleNotifier.value =
            const MicLevelSample(level: 0.0, db: -60.0, active: false);
      } else {
        meterTimer?.cancel();
        meterTimer =
            Timer.periodic(const Duration(milliseconds: 60), (_) async {
          if (!sheetOpen) return;
          final sample = await IosSystemBridge.getMicLevel();
          if (!sheetOpen) return;
          // Isolated ValueNotifier update: zero full-sheet rebuilds during scroll!
          micSampleNotifier.value = sample;
        });
      }
    });

    showBrutalSheet<void>(
      context: context,
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          sheetSetState = setSheetState;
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
                  valueLabel:
                      _muted ? 'MUTED' : '${(_gameVolume * 100).round()}%',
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
                ValueListenableBuilder<MicLevelSample>(
                  valueListenable: micSampleNotifier,
                  builder: (_, sample, _) => BrutalLevelMeter(
                    level: sample.level,
                    db: sample.db,
                    active: sample.active,
                  ),
                ),
                const SizedBox(height: 12),
                BrutalSlider(
                  label: _micGainSettable
                      ? 'IPHONE MIC GAIN (HW)'
                      : 'IPHONE MIC GAIN (SYSTEM/TIKTOK)',
                  valueLabel: '${(_micGain * 100).round()}%',
                  value: _micGain,
                  color: _micGainSettable ? BrutalColors.yellow : BrutalColors.orange,
                  onChanged: (value) {
                    update(() => _micGain = value);
                    IosSystemBridge.setMicGain(value).then((status) {
                      if (!sheetOpen || !mounted) return;
                      setState(() {
                        _micGainSettable = status.settable;
                      });
                      sheetSetState?.call(() {});
                    });
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  _micGainSettable
                      ? 'Coba ngomong sambil geser slider — bar meter di atas langsung naik-turun real-time.'
                      : 'Bar meter menampilkan input mic iPhone real-time. Mode iOS/ReplayKit saat ini mengunci gain HW di sisi sistem — atur LAPTOP GAME AUDIO untuk menyeimbangkan suara game vs suara kamu.',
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
    ).whenComplete(() {
      sheetOpen = false;
      sheetSetState = null;
      meterTimer?.cancel();
      meterTimer = null;
      micSampleNotifier.dispose();
      IosSystemBridge.stopMicMeter();
    });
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
              label: 'HOST ${widget.hostIp ?? "OFFLINE"}:${widget.hostPort} (${_statusNotifier.value})',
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

  Widget _buildScreenPane(bool hasLiveVideo) {
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final tx = _screenOffsetX * constraints.maxWidth * 0.5;
          final ty = _screenOffsetY * constraints.maxHeight * 0.5;

          final Widget screenContent = hasLiveVideo
              ? RTCVideoView(
                  _client!.renderer,
                  objectFit: _screenCover
                      ? RTCVideoViewObjectFit.RTCVideoViewObjectFitCover
                      : RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                )
              : Center(
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 12),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF17171C),
                        border: Border.all(
                          color: BrutalColors.yellow.withValues(alpha: 0.7),
                          width: 2,
                        ),
                      ),
                      child: Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _hasHost ? Icons.cast_connected : Icons.videocam,
                                size: 40,
                                color:
                                    BrutalColors.yellow.withValues(alpha: 0.8),
                              ),
                              const SizedBox(height: 6),
                              ValueListenableBuilder<String>(
                                valueListenable: _statusNotifier,
                                builder: (_, statusText, _) => Text(
                                  _hasHost
                                      ? statusText
                                      : 'FACECAM STUDIO PREVIEW',
                                  style: BrutalTokens.display.copyWith(
                                    color: BrutalColors.stageText,
                                    fontSize: 15.5,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _connectionError ??
                                    (_hasHost
                                        ? 'Menunggu stream H.264 + Opus dari ${widget.hostName ?? widget.hostIp}...'
                                        : 'Atur SCREEN, CAM STUDIO, AUDIO & simpan ke PRESETS.'),
                                style: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.copyWith(
                                      color: BrutalColors.white
                                          .withValues(alpha: 0.75),
                                      fontSize: 11.5,
                                    ),
                                textAlign: TextAlign.center,
                              ),
                              if (_connectionError != null && _hasHost) ...[
                                const SizedBox(height: 10),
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
                );

          final videoW = (_client?.renderer.videoWidth ?? 0).toDouble();
          final videoH = (_client?.renderer.videoHeight ?? 0).toDouble();
          final videoSize = Size(
            videoW > 1 ? videoW : 1280.0,
            videoH > 1 ? videoH : 720.0,
          );

          final isIdentityTransform = _screenScale == 1.0 &&
              _screenOffsetX == 0.0 &&
              _screenOffsetY == 0.0 &&
              _screenQuarterTurns == 0;
          final Widget transformedScreen = isIdentityTransform
              ? screenContent
              : Transform.translate(
                  offset: Offset(tx, ty),
                  child: Transform.scale(
                    scale: _screenScale,
                    alignment: Alignment.center,
                    child: RotatedBox(
                      quarterTurns: _screenQuarterTurns,
                      child: screenContent,
                    ),
                  ),
                );

          return ClipRect(
            child: ColoredBox(
              color: BrutalColors.stage,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_remoteMode)
                    RemoteScreenTouchSurface(
                      sink: _activeInputSink,
                      mode: _pointerMode,
                      sensitivity: _pointerSensitivity,
                      dragLocked: _dragLocked,
                      currentZoom: _hostZoom,
                      paneSize: constraints.biggest,
                      videoSize: videoSize,
                      cover: _screenCover,
                      screenScale: _screenScale,
                      screenOffsetX: _screenOffsetX,
                      screenOffsetY: _screenOffsetY,
                      quarterTurns: _screenQuarterTurns,
                      onPulse: _triggerClickPulse,
                      onPinchZoom: _handlePinchZoom,
                      child: transformedScreen,
                    )
                  else
                    transformedScreen,
                  if (_remoteMode)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ValueListenableBuilder<RemoteClickPulse?>(
                          valueListenable: _clickPulseNotifier,
                          builder: (_, pulse, _) {
                            if (pulse == null) return const SizedBox.shrink();
                            final left = (pulse.position.dx - 20).clamp(
                                0.0,
                                (constraints.maxWidth - 40)
                                    .clamp(0.0, 9999.0));
                            final top = (pulse.position.dy - 20).clamp(
                                0.0,
                                (constraints.maxHeight - 40)
                                    .clamp(0.0, 9999.0));
                            return Align(
                              alignment: Alignment.topLeft,
                              child: Transform.translate(
                                offset: Offset(left, top),
                                child: Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: pulse.color.withValues(alpha: 0.2),
                                    border: Border.all(
                                      color: pulse.color,
                                      width: 2,
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: pulse.color,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _openChatStudio() {
    final urlController = TextEditingController(text: _chatUrl);
    showBrutalSheet<void>(
      context: context,
      scrim: false,
      maxHeightFraction: 0.56,
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          void update(VoidCallback fn) {
            setState(fn);
            setSheetState(() {});
            _persistLibrary();
          }

          final wNorm = ((_chatWidthFrac - _minChatWidth) /
                  (_maxChatWidth - _minChatWidth))
              .clamp(0.0, 1.0);
          final hNorm = ((_chatHeightFrac - _minChatHeight) /
                  (_maxChatHeight - _minChatHeight))
              .clamp(0.0, 1.0);

          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('LIVE CHAT OVERLAY',
                        style: Theme.of(context).textTheme.titleLarge),
                    BrutalBadge(
                      label: _chat.status,
                      color: _chat.isConnected
                          ? BrutalColors.mint
                          : BrutalColors.yellow,
                      small: true,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: urlController,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    labelText: 'LINK LIVE / CHAT WIDGET URL',
                    hintText: 'YouTube Live / Twitch / TikFinity Widget URL',
                    filled: true,
                    fillColor: BrutalColors.white,
                    border: OutlineInputBorder(
                      borderSide: BorderSide(
                          color: BrutalColors.ink, width: BrutalTokens.stroke),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    BrutalButton(
                      label: _chat.isConnecting ? 'CONNECTING...' : 'CONNECT CHAT',
                      icon: Icons.link,
                      small: true,
                      variant: BrutalVariant.mint,
                      onPressed: () async {
                        final input = urlController.text.trim();
                        update(() {
                          _chatUrl = input;
                          _chatOverlayEnabled = true;
                        });
                        await _chat.connect(input);
                        if (mounted) setState(() {});
                        setSheetState(() {});
                      },
                    ),
                    if (_chat.platform == LiveChatPlatform.tiktok &&
                        _chat.activeUrl != null)
                      BrutalButton(
                        label: 'BUKA WEBVIEW',
                        icon: Icons.open_in_browser,
                        small: true,
                        variant: BrutalVariant.blue,
                        onPressed: () async {
                          update(() => _chatOverlayEnabled = true);
                          await _chat.connect(_chat.activeUrl!,
                              forceWebView: true);
                          if (mounted) setState(() {});
                          setSheetState(() {});
                        },
                      ),
                    BrutalButton(
                      label: '+ TEST CHAT',
                      icon: Icons.add_comment,
                      small: true,
                      variant: BrutalVariant.primary,
                      onPressed: () {
                        update(() => _chatOverlayEnabled = true);
                        _chat.pushTestMessage();
                        setSheetState(() {});
                      },
                    ),
                    BrutalButton(
                      label: 'STOP / CLEAR',
                      small: true,
                      variant: BrutalVariant.danger,
                      onPressed: () async {
                        await _chat.disconnect();
                        _chat.clearMessages();
                        update(() => _chatOverlayEnabled = false);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Support langsung: YouTube Live & Twitch. Untuk TikTok Live, tempel Chat Widget URL (TikFinity / StreamElements / SocialStream) agar transparan tanpa blokir.',
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontSize: 11.5),
                ),
                if (_chat.infoNotice != null) ...[
                  const SizedBox(height: 10),
                  BrutalCard(
                    color: BrutalColors.yellow,
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      _chat.infoNotice!,
                      style: BrutalTokens.mono.copyWith(fontSize: 11),
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                BrutalToggle(
                  value: _chatOverlayEnabled,
                  offLabel: 'OVERLAY OFF',
                  onLabel: 'OVERLAY ON',
                  onChanged: (v) => update(() => _chatOverlayEnabled = v),
                ),
                const SizedBox(height: 10),
                BrutalToggle(
                  value: _chatShowInClean,
                  offLabel: 'SEMBUNYI DI CLEAN',
                  onLabel: 'TAMPIL DI CLEAN',
                  onChanged: (v) => update(() => _chatShowInClean = v),
                ),
                const SizedBox(height: 10),
                BrutalToggle(
                  value: _chatInteractive,
                  offLabel: 'TEMBUS SENTUH',
                  onLabel: 'BISA SCROLL',
                  onChanged: (v) => update(() => _chatInteractive = v),
                ),
                const SizedBox(height: 14),
                BrutalSlider(
                  label: 'LEBAR CHAT',
                  valueLabel: '${(_chatWidthFrac * 100).round()}%',
                  value: wNorm,
                  color: BrutalColors.blue,
                  onChanged: (v) => update(() {
                    _chatWidthFrac =
                        _minChatWidth + v * (_maxChatWidth - _minChatWidth);
                  }),
                ),
                const SizedBox(height: 10),
                BrutalSlider(
                  label: 'TINGGI CHAT',
                  valueLabel: '${(_chatHeightFrac * 100).round()}%',
                  value: hNorm,
                  color: BrutalColors.mint,
                  onChanged: (v) => update(() {
                    _chatHeightFrac =
                        _minChatHeight + v * (_maxChatHeight - _minChatHeight);
                  }),
                ),
                const SizedBox(height: 10),
                BrutalSlider(
                  label: 'POSISI X CHAT',
                  valueLabel: '${(_chatPosX * 100).round()}%',
                  value: _chatPosX.clamp(0.0, 1.0),
                  color: BrutalColors.yellow,
                  onChanged: (v) => update(() => _chatPosX = v),
                ),
                const SizedBox(height: 10),
                BrutalSlider(
                  label: 'POSISI Y CHAT',
                  valueLabel: '${(_chatPosY * 100).round()}%',
                  value: _chatPosY.clamp(0.0, 1.0),
                  color: BrutalColors.yellow,
                  onChanged: (v) => update(() => _chatPosY = v),
                ),
                const SizedBox(height: 16),
                BrutalButton(
                  label: 'DONE',
                  variant: BrutalVariant.mint,
                  expanded: true,
                  onPressed: () => Navigator.pop(sheetCtx),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget? _buildCameraVideo({required bool cover}) {
    if (!_facecam.isActive) return null;
    if (_facecam.usesSegmentedTexture && _facecam.segmentedTextureId != null) {
      final texSize = _facecam.segmentedSize;
      return FittedBox(
        fit: cover ? BoxFit.cover : BoxFit.contain,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: texSize.width,
          height: texSize.height,
          child: Texture(textureId: _facecam.segmentedTextureId!),
        ),
      );
    }
    return RTCVideoView(
      _facecam.renderer,
      mirror: _facecam.isMirrored,
      objectFit: cover
          ? RTCVideoViewObjectFit.RTCVideoViewObjectFitCover
          : RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
    );
  }

  Widget _buildChatOverlay() {
    final viewport = MediaQuery.sizeOf(context);
    final boxW = (viewport.width * _chatWidthFrac).clamp(140.0, viewport.width);
    final boxH =
        (viewport.height * _chatHeightFrac).clamp(90.0, viewport.height * 0.7);
    final maxLeft = (viewport.width - boxW).clamp(0.0, double.infinity);
    final maxTop = (viewport.height - boxH).clamp(0.0, double.infinity);
    final left = (_chatPosX * maxLeft).clamp(0.0, maxLeft);
    final top = (_chatPosY * maxTop).clamp(0.0, maxTop);

    Widget inner;
    if (_chat.isWebViewMode && Platform.isIOS) {
      inner = UiKitView(
        key: ValueKey<String>(_chat.webViewUrl!),
        viewType: 'ar.remote/chat_webview',
        creationParams: <String, dynamic>{'url': _chat.webViewUrl!},
        creationParamsCodec: const StandardMessageCodec(),
      );
    } else if (_chat.isWebViewMode && Platform.isAndroid) {
      inner = AndroidView(
        key: ValueKey<String>(_chat.webViewUrl!),
        viewType: 'ar.remote/chat_webview',
        creationParams: <String, dynamic>{'url': _chat.webViewUrl!},
        creationParamsCodec: const StandardMessageCodec(),
      );
    } else {
      final msgs = _chat.messages;
      inner = Container(
        decoration: BoxDecoration(
          color: const Color(0xCC0A0A0A),
          border: Border.all(
            color: _cleanMode ? Colors.transparent : BrutalColors.yellow,
            width: _cleanMode ? 0 : 2,
          ),
          borderRadius: const BorderRadius.all(BrutalTokens.radiusCard),
        ),
        padding: const EdgeInsets.all(8),
        child: msgs.isEmpty
            ? Center(
                child: Text(
                  _chat.isConnected
                      ? 'Menunggu komentar masuk (${_chat.status})...'
                      : 'Tekan + TEST CHAT atau CONNECT LINK LIVE di menu CHAT',
                  style: BrutalTokens.mono.copyWith(
                    color: BrutalColors.white.withValues(alpha: 0.75),
                    fontSize: 10.5,
                  ),
                  textAlign: TextAlign.center,
                ),
              )
            : ListView.builder(
                reverse: true,
                padding: EdgeInsets.zero,
                itemCount: msgs.length,
                itemBuilder: (ctx, i) {
                  final msg = msgs[msgs.length - 1 - i];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xE614141A),
                        border: Border.all(
                          color: BrutalColors.ink,
                          width: 2,
                        ),
                        borderRadius:
                            const BorderRadius.all(BrutalTokens.radiusBadge),
                      ),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            if (msg.badge != null)
                              TextSpan(
                                text: '[${msg.badge}] ',
                                style: BrutalTokens.mono.copyWith(
                                  color: BrutalColors.yellow,
                                  fontSize: 10,
                                ),
                              ),
                            TextSpan(
                              text: '${msg.author}: ',
                              style: BrutalTokens.mono.copyWith(
                                color: BrutalColors.mint,
                                fontSize: 11,
                              ),
                            ),
                            TextSpan(
                              text: msg.text,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(
                                    color: BrutalColors.white,
                                    fontSize: 12,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
      );
    }

    return Positioned(
      left: left,
      top: top,
      width: boxW,
      height: boxH,
      child: RepaintBoundary(
        child: IgnorePointer(
          ignoring: !_chatInteractive,
          child: Container(
            decoration: (!_cleanMode && _chat.isWebViewMode)
                ? BoxDecoration(
                    border: Border.all(color: BrutalColors.yellow, width: 2),
                  )
                : null,
            child: inner,
          ),
        ),
      ),
    );
  }

  Widget _buildWebcamSplitPane() {
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final tx = _camPaneOffsetX * constraints.maxWidth * 0.5;
          final ty = _camPaneOffsetY * constraints.maxHeight * 0.5;

          Widget camContent;
          final liveCam = _camOn ? _buildCameraVideo(cover: _camPaneCover) : null;
          if (liveCam != null) {
            camContent = liveCam;
          } else if (_cleanMode && !_camOn) {
            camContent = const ColoredBox(color: BrutalColors.stage);
          } else {
            camContent = GestureDetector(
              onTap: !_camOn ? _toggleCamera : null,
              child: Container(
                color: const Color(0xFF14141A),
                alignment: Alignment.center,
                padding: const EdgeInsets.all(12),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _camOn ? Icons.videocam : Icons.videocam_off,
                        size: 36,
                        color: _camOn
                            ? BrutalColors.mint
                            : BrutalColors.yellow.withValues(alpha: 0.75),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _camOn
                            ? 'WEBCAM SPLIT ACTIVE'
                            : 'WEBCAM SPLIT PANE (OFF)',
                        style: BrutalTokens.mono.copyWith(
                          color: BrutalColors.white,
                          fontSize: 12,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      if (!_camOn && !_cleanMode) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Tap di sini atau tombol CAM ON untuk menyalakan kamera',
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    color: BrutalColors.white
                                        .withValues(alpha: 0.65),
                                    fontSize: 11,
                                  ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          }

          return ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(
                  color: const Color(0xFF101014),
                  child: Transform.translate(
                    offset: Offset(tx, ty),
                    child: Transform.scale(
                      scale: _camPaneScale,
                      alignment: Alignment.center,
                      child: RotatedBox(
                        quarterTurns: _camQuarterTurns,
                        child: camContent,
                      ),
                    ),
                  ),
                ),
                if (_camOn && _showLiveTag)
                  Positioned(
                    left: 12,
                    bottom: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: BrutalColors.magenta,
                        border: Border.all(color: BrutalColors.ink, width: 2),
                        borderRadius:
                            const BorderRadius.all(BrutalTokens.radiusBadge),
                      ),
                      child: Text(
                        'LIVE',
                        style: BrutalTokens.mono.copyWith(
                          color: BrutalColors.white,
                          fontSize: 10,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSplitStage(bool hasLiveVideo) {
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isLandscape = constraints.maxWidth > constraints.maxHeight;
          final firstFlex = (_splitRatio * 100).round().clamp(25, 75);
          final secondFlex = (100 - firstFlex).clamp(25, 75);
          final firstPane = _layoutMode == StageLayoutMode.splitGameFirst
              ? _buildScreenPane(hasLiveVideo)
              : _buildWebcamSplitPane();
          final secondPane = _layoutMode == StageLayoutMode.splitGameFirst
              ? _buildWebcamSplitPane()
              : _buildScreenPane(hasLiveVideo);
          final dividerSize = _borderWidth.clamp(0.0, 6.0);
          final divider = dividerSize > 0
              ? Container(
                  width: isLandscape ? dividerSize : double.infinity,
                  height: isLandscape ? double.infinity : dividerSize,
                  color: _borderColor,
                )
              : const SizedBox.shrink();

          final children = <Widget>[
            Expanded(flex: firstFlex, child: firstPane),
            divider,
            Expanded(flex: secondFlex, child: secondPane),
          ];
          return isLandscape ? Row(children: children) : Column(children: children);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasLiveVideo = _client != null && _client!.hasStream;
    final isSplit = _layoutMode != StageLayoutMode.floating;

    return Scaffold(
      backgroundColor: BrutalColors.stage,
      resizeToAvoidBottomInset: false,
      body: Listener(
        onPointerDown: (_) {
          _activePointers += 1;
          if (_cleanMode && _activePointers >= 3) {
            _exitCleanMode();
          }
        },
        onPointerUp: (_) => _activePointers = (_activePointers - 1).clamp(0, 10),
        onPointerCancel: (_) =>
            _activePointers = (_activePointers - 1).clamp(0, 10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Layer 1 & 2: Either full-canvas Split Layout OR Screen + Floating Facecam
            if (isSplit)
              _buildSplitStage(hasLiveVideo)
            else ...[
              Positioned.fill(child: _buildScreenPane(hasLiveVideo)),
              if (_camOn)
                Positioned(
                  left: _camOffset.dx,
                  top: _camOffset.dy,
                  child: RepaintBoundary(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onScaleStart: (_) => _scaleAtGestureStart = _camScale,
                      onScaleUpdate: (details) => setState(() {
                        final viewport = MediaQuery.of(context).size;
                        final nextScale = (_scaleAtGestureStart * details.scale)
                            .clamp(_minCamScale, _maxCamScale);
                        _camScale = nextScale;
                        _camOffset = _clampCamOffset(
                          _camOffset + details.focalPointDelta,
                          viewport,
                          nextScale,
                        );
                      }),
                      onScaleEnd: (_) => _persistLibrary(),
                      child: FacecamFrame(
                        shape: _shape,
                        size: _baseCamSize * _camScale,
                        borderWidth: _borderWidth,
                        borderColor: _borderColor,
                        shadowColor: _shadowColor,
                        tagLabel: _showLiveTag ? 'LIVE' : null,
                        child: _facecam.isActive
                            ? RotatedBox(
                                quarterTurns: _camQuarterTurns,
                                child: _buildCameraVideo(cover: true),
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
            ],

            // Layer 2.5: Live Chat Overlay (YouTube Live, Twitch, TikFinity/Widget URL)
            if (_chatOverlayEnabled && (!_cleanMode || _chatShowInClean))
              _buildChatOverlay(),

            // Layer 3: TikTok Live Safe-Area Guide (NEVER shown in Clean Feed Mode)
            if (!_cleanMode && _safeArea)
              const Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(painter: _SafeAreaGuide()),
                ),
              ),

            // Layer 4: Isolated Top Telemetry Strip & Sleek Dark Control Dock
            if (!_cleanMode) _buildTelemetryStrip(),
            if (!_cleanMode) _buildControlDock(),

            // Transient Pinch-to-Zoom pill (isolated ValueListenableBuilder — 0 StageScreen rebuilds!)
            if (_remoteMode)
              Positioned(
                top: _cleanMode ? 16 : 56,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: ValueListenableBuilder<double?>(
                    valueListenable: _pinchHudNotifier,
                    builder: (_, zoomVal, _) {
                      if (zoomVal == null) return const SizedBox.shrink();
                      return Center(
                        child: BrutalBadge(
                          label:
                              'ZOOM ${_formatZoom(zoomVal)}x${zoomVal > 1.01 && _hostFollowCursor ? ' · FOLLOW' : ''}',
                          color: BrutalColors.stageSurface,
                          textColor: BrutalColors.stageText,
                        ),
                      );
                    },
                  ),
                ),
              ),

            // Hidden Clean-Mode exit zone (double-tap / long-press top-right or 3-finger tap anywhere)
            if (_cleanMode)
              Positioned(
                top: 0,
                right: 0,
                width: 72,
                height: 72,
                child: Semantics(
                  label: 'Double tap or long press to exit clean feed mode',
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onDoubleTap: _exitCleanMode,
                    onLongPress: _exitCleanMode,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _formatZoom(double z) {
    final s = z.toStringAsFixed(2);
    return s.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  Widget _buildTelemetryStrip() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: RepaintBoundary(
        child: SafeArea(
          bottom: false,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              color: BrutalColors.stageSurface,
              border: Border(
                bottom: BorderSide(color: BrutalColors.stageBorder, width: 1),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: ValueListenableBuilder<TelemetryDto?>(
                valueListenable: _telemetryNotifier,
                builder: (_, live, _) {
                  final t = live ?? widget.telemetry;
                  final isLive = live != null;
                  final rtt = _client?.latestRttMs ?? t.rttMs;
                  final mbps = (t.bitrateKbps / 1000).toStringAsFixed(1);
                  return Row(
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.of(context).pop(),
                        child: const Padding(
                          padding: EdgeInsets.only(right: 10),
                          child: Icon(Icons.arrow_back,
                              color: BrutalColors.stageText, size: 19),
                        ),
                      ),
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isLive
                              ? BrutalColors.mint
                              : (_hasHost
                                  ? BrutalColors.yellow
                                  : BrutalColors.stageMuted),
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          child: ValueListenableBuilder<String>(
                            valueListenable: _statusNotifier,
                            builder: (_, statusText, _) {
                              final lead = isLive
                                  ? '${t.encodeFps.toStringAsFixed(0)} FPS'
                                  : (_hasHost ? statusText : 'PREVIEW');
                              return Row(
                                children: [
                                  Text(
                                    '$lead  ·  $rtt ms  ·  $mbps Mbps  ·  ${t.encoderBadge}',
                                    style: BrutalTokens.mono.copyWith(
                                      fontSize: 11,
                                      color: BrutalColors.stageText,
                                    ),
                                  ),
                                  if (_client?.isUsbConnection == true) ...[
                                    const SizedBox(width: 8),
                                    const BrutalBadge(
                                      label: 'USB',
                                      icon: Icons.usb,
                                      color: BrutalColors.stageRaised,
                                      textColor: BrutalColors.stageText,
                                      small: true,
                                    ),
                                  ],
                                  if (_remoteMode) ...[
                                    const SizedBox(width: 8),
                                    GestureDetector(
                                      onTap: (!_hostAccessibilityGranted ||
                                              !_hostInputEnabled)
                                          ? _showAccessibilityHelp
                                          : () => setState(() {
                                                _pointerMode = _pointerMode ==
                                                        RemotePointerMode
                                                            .touchpad
                                                    ? RemotePointerMode
                                                        .directTouch
                                                    : RemotePointerMode
                                                        .touchpad;
                                              }),
                                      child: BrutalBadge(
                                        label: !_hostInputEnabled
                                            ? 'Blocked'
                                            : (!_hostAccessibilityGranted
                                                ? 'Accessibility'
                                                : (_pointerMode ==
                                                        RemotePointerMode
                                                            .touchpad
                                                    ? 'Touchpad'
                                                    : 'Direct')),
                                        icon: !_hostInputEnabled
                                            ? Icons.lock_outline
                                            : (!_hostAccessibilityGranted
                                                ? Icons.warning_amber_rounded
                                                : (_pointerMode ==
                                                        RemotePointerMode
                                                            .touchpad
                                                    ? Icons.touch_app_outlined
                                                    : Icons.ads_click)),
                                        color: !_hostInputEnabled
                                            ? BrutalColors.danger
                                            : (!_hostAccessibilityGranted
                                                ? BrutalColors.orange
                                                : BrutalColors.stageRaised),
                                        textColor: BrutalColors.white,
                                        small: true,
                                      ),
                                    ),
                                  ],
                                  if (_hostZoom > 1.01) ...[
                                    const SizedBox(width: 8),
                                    GestureDetector(
                                      onTap: _openScreenStudio,
                                      child: BrutalBadge(
                                        label:
                                            '${_formatZoom(_hostZoom)}x${_hostFollowCursor ? ' Follow' : ''}',
                                        color: BrutalColors.stageRaised,
                                        textColor: BrutalColors.stageText,
                                        small: true,
                                      ),
                                    ),
                                  ],
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          if (_remoteMode) {
                            _enterRemoteCleanMode();
                          } else {
                            setState(() => _cleanMode = true);
                            _hint(
                                'Clean Mode aktif — tap 3 jari atau double-tap pojok kanan atas untuk keluar');
                          }
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(2),
                          child: Icon(Icons.fullscreen,
                              color: BrutalColors.stageMuted, size: 20),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildControlDock() {
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    if (_remoteMode) {
      return Positioned(
        left: 10,
        right: 10,
        bottom: 10 + keyboardInset,
        child: RepaintBoundary(
          child: SafeArea(
            top: false,
            bottom: keyboardInset == 0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_keyboardOpen) ...[
                  RemoteVirtualKeyboardBar(
                    sink: _activeInputSink,
                    isMacHost: _isMacHost,
                    onClose: () {
                      FocusScope.of(context).unfocus();
                      setState(() => _keyboardOpen = false);
                    },
                  ),
                  const SizedBox(height: 6),
                ] else if (_quickKeysOpen) ...[
                  RemoteQuickKeysDrawer(
                    sink: _activeInputSink,
                    isMacHost: _isMacHost,
                    hostZoom: _hostZoom,
                    hostFollowCursor: _hostFollowCursor,
                    onAdjustHostZoom: _adjustHostZoomBy,
                    onToggleHostFollow: () {
                      final next = !_hostFollowCursor;
                      setState(() => _hostFollowCursor = next);
                      _client?.setHostViewport(
                          zoom: _hostZoom, followCursor: next);
                    },
                    onClose: () => setState(() => _quickKeysOpen = false),
                  ),
                  const SizedBox(height: 6),
                ] else if (_trackpadOpen) ...[
                  VirtualTrackpadDrawer(
                    sink: _activeInputSink,
                    sensitivity: _pointerSensitivity,
                    dragLocked: _dragLocked,
                    onToggleDragLock: _toggleDragLock,
                    onClose: () => setState(() => _trackpadOpen = false),
                  ),
                  const SizedBox(height: 6),
                ],
                if (!_keyboardOpen)
                  RemoteControlDock(
                    sink: _activeInputSink,
                    pointerMode: _pointerMode,
                    sensitivity: _pointerSensitivity,
                    dragLocked: _dragLocked,
                    hostZoom: _hostZoom,
                    trackpadOpen: _trackpadOpen,
                    keyboardOpen: _keyboardOpen,
                    quickKeysOpen: _quickKeysOpen,
                    hostInputEnabled: _hostInputEnabled,
                    hostAccessibilityGranted: _hostAccessibilityGranted,
                    isMacHost: _isMacHost,
                    onTogglePointerMode: () {
                      final next = _pointerMode == RemotePointerMode.touchpad
                          ? RemotePointerMode.directTouch
                          : RemotePointerMode.touchpad;
                      setState(() => _pointerMode = next);
                      _hint(next == RemotePointerMode.touchpad
                          ? 'Mode TOUCHPAD: geser 1 jari gerak kursor, 2 jari scroll/klik kanan.'
                          : 'Mode DIRECT TOUCH: tap langsung di lokasi layar, tahan untuk klik kanan.');
                    },
                    onCycleSensitivity: _cyclePointerSensitivity,
                    onToggleDragLock: _toggleDragLock,
                    onAdjustHostZoom: _adjustHostZoomBy,
                    onToggleTrackpad: () => setState(() {
                      _trackpadOpen = !_trackpadOpen;
                      if (_trackpadOpen) {
                        _keyboardOpen = false;
                        _quickKeysOpen = false;
                      }
                    }),
                    onToggleKeyboard: () => setState(() {
                      _keyboardOpen = !_keyboardOpen;
                      if (_keyboardOpen) {
                        _trackpadOpen = false;
                        _quickKeysOpen = false;
                      }
                    }),
                    onToggleQuickKeys: () => setState(() {
                      _quickKeysOpen = !_quickKeysOpen;
                      if (_quickKeysOpen) {
                        _trackpadOpen = false;
                        _keyboardOpen = false;
                      }
                    }),
                    onEnterCleanMode: _enterRemoteCleanMode,
                    onShowAccessibilityHelp: _showAccessibilityHelp,
                    onExitRemoteMode: () => _setRemoteMode(false),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return Positioned(
      left: 10,
      right: 10,
      bottom: 10,
      child: RepaintBoundary(
        child: SafeArea(
          top: false,
          child: BrutalCard(
            color: BrutalColors.stageSurface,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                BrutalToggle(
                  value: _remoteMode,
                  onLabel: 'REMOTE MODE',
                  offLabel: 'STREAM LOCK',
                  dark: true,
                  onChanged: _setRemoteMode,
                ),
                const SizedBox(height: 8),
                RepaintBoundary(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    child: Row(
                      children: [
                      BrutalButton(
                        label: 'Screen',
                        icon: Icons.aspect_ratio_outlined,
                        small: true,
                        dark: true,
                        variant: BrutalVariant.ghost,
                        onPressed: _openScreenStudio,
                      ),
                      const SizedBox(width: 5),
                      BrutalButton(
                        label: _camOn ? 'Cam Off' : 'Cam On',
                        icon: _camOn
                            ? Icons.videocam_off_outlined
                            : Icons.videocam_outlined,
                        small: true,
                        dark: true,
                        variant:
                            _camOn ? BrutalVariant.mint : BrutalVariant.ghost,
                        onPressed: _toggleCamera,
                      ),
                      const SizedBox(width: 5),
                      BrutalButton(
                        label: 'Cam Studio',
                        icon: Icons.face_outlined,
                        small: true,
                        dark: true,
                        variant: BrutalVariant.ghost,
                        onPressed: _openCamStudio,
                      ),
                      const SizedBox(width: 5),
                      BrutalButton(
                        label: 'Audio',
                        icon: Icons.volume_up_outlined,
                        small: true,
                        dark: true,
                        variant: BrutalVariant.ghost,
                        onPressed: _openAudio,
                      ),
                      const SizedBox(width: 5),
                      BrutalButton(
                        label: _chatOverlayEnabled ? 'Chat On' : 'Chat',
                        icon: Icons.chat_bubble_outline,
                        small: true,
                        dark: true,
                        variant: _chatOverlayEnabled
                            ? BrutalVariant.mint
                            : BrutalVariant.ghost,
                        onPressed: _openChatStudio,
                      ),
                      const SizedBox(width: 5),
                      BrutalButton(
                        label: 'Presets',
                        icon: Icons.bookmarks_outlined,
                        small: true,
                        dark: true,
                        variant: BrutalVariant.ghost,
                        onPressed: _openPresets,
                      ),
                      const SizedBox(width: 5),
                      BrutalButton(
                        label: _facecam.isTorchOn ? 'Flash On' : 'Flash',
                        icon: _facecam.isTorchOn
                            ? Icons.flash_on
                            : Icons.flash_off_outlined,
                        small: true,
                        dark: true,
                        variant: _facecam.isTorchOn
                            ? BrutalVariant.primary
                            : BrutalVariant.ghost,
                        onPressed: _toggleTorch,
                      ),
                      const SizedBox(width: 5),
                      BrutalButton(
                        label: 'Stream',
                        icon: Icons.tune,
                        small: true,
                        dark: true,
                        variant: BrutalVariant.ghost,
                        onPressed: _openQuality,
                      ),
                      const SizedBox(width: 5),
                      BrutalButton(
                        label: 'Clean',
                        icon: Icons.fullscreen,
                        small: true,
                        dark: true,
                        variant: BrutalVariant.ghost,
                        onPressed: () {
                          setState(() => _cleanMode = true);
                          _hint(
                              'Clean Mode aktif — tap 3 jari atau double-tap pojok kanan atas untuk keluar');
                        },
                      ),
                    ],
                  ),
                ),
                ),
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
