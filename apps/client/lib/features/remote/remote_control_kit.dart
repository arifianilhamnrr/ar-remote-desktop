import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/brutal_tokens.dart';
import '../../theme/brutal_widgets.dart';

/// How finger touches on the mirrored screen control the host cursor (`F-28`).
enum RemotePointerMode {
  /// Laptop-style relative trackpad (1-finger move, tap=left, 2-finger tap=right, 2-finger drag=scroll).
  touchpad,

  /// Tap directly at screen coordinates (tap=left click at spot, long-press=right click, drag=left drag).
  directTouch,
}

/// Decoupled input sink implemented by `WebrtcClient` (over `input-fast` /
/// `ctrl-reliable` DataChannels + WebSocket fallback) and test fakes.
abstract interface class RemoteInputSink {
  void sendMouseMoveAbs(double x, double y);
  void sendMouseMoveRel(double dx, double dy);
  void sendMouseButton(String button, {required bool down});
  void sendMouseClick(String button);
  void sendDoubleClick();
  void sendMouseScroll(int dx, int dy);
  void sendKeyTap(
    int hidKeycode, {
    bool ctrl = false,
    bool shift = false,
    bool alt = false,
    bool meta = false,
  });
  void sendText(String text);
  void sendShortcut(String shortcut);
}

/// Visual tap/click pulse rendered briefly on the mirrored screen in Remote Mode.
class RemoteClickPulse {
  const RemoteClickPulse({
    required this.position,
    required this.color,
    required this.label,
  });

  final Offset position;
  final Color color;
  final String label;
}

/// Map a local touch/mouse point inside the screen pane back to normalized
/// `(0.0..=1.0, 0.0..=1.0)` video frame coordinates, accurately reversing
/// pan (`screenOffsetX/Y`), scale (`screenScale`), rotation (`quarterTurns`),
/// and `BoxFit.contain` / `BoxFit.cover` letterboxing.
Offset mapScreenTapToNormalized({
  required Offset localPosition,
  required Size paneSize,
  required Size videoSize,
  required bool cover,
  required double screenScale,
  required double screenOffsetX,
  required double screenOffsetY,
  required int quarterTurns,
}) {
  if (paneSize.width <= 1 || paneSize.height <= 1) {
    return const Offset(0.5, 0.5);
  }
  final tx = screenOffsetX * paneSize.width * 0.5;
  final ty = screenOffsetY * paneSize.height * 0.5;
  final scale = screenScale <= 0.01 ? 1.0 : screenScale;
  final cx = paneSize.width * 0.5;
  final cy = paneSize.height * 0.5;

  // Invert Transform.translate(tx, ty) then Transform.scale(scale, center).
  final ux = (localPosition.dx - tx - cx) / scale + cx;
  final uy = (localPosition.dy - ty - cy) / scale + cy;

  // Compute the unrotated content box (swapped width/height for 90°/270° turns).
  final turns = ((quarterTurns % 4) + 4) % 4;
  final swapped = turns == 1 || turns == 3;
  final boxW = swapped ? paneSize.height : paneSize.width;
  final boxH = swapped ? paneSize.width : paneSize.height;

  // Invert RotatedBox(quarterTurns) around the pane center.
  final relX = ux - cx;
  final relY = uy - cy;
  late final double rotX;
  late final double rotY;
  switch (turns) {
    case 1: // 90 deg CW -> invert is 90 deg CCW
      rotX = relY + boxW * 0.5;
      rotY = -relX + boxH * 0.5;
    case 2: // 180 deg
      rotX = -relX + boxW * 0.5;
      rotY = -relY + boxH * 0.5;
    case 3: // 270 deg CW -> invert is 90 deg CW
      rotX = -relY + boxW * 0.5;
      rotY = relX + boxH * 0.5;
    default:
      rotX = ux;
      rotY = uy;
  }

  // Invert BoxFit.contain / BoxFit.cover inside (boxW x boxH).
  final vw = videoSize.width > 1 ? videoSize.width : 16.0;
  final vh = videoSize.height > 1 ? videoSize.height : 9.0;
  final videoAspect = vw / vh;
  final boxAspect = boxW / boxH;

  late final double renderW;
  late final double renderH;
  if (cover) {
    if (boxAspect > videoAspect) {
      renderW = boxW;
      renderH = boxW / videoAspect;
    } else {
      renderH = boxH;
      renderW = boxH * videoAspect;
    }
  } else {
    if (boxAspect > videoAspect) {
      renderH = boxH;
      renderW = boxH * videoAspect;
    } else {
      renderW = boxW;
      renderH = boxW / videoAspect;
    }
  }

  final left = (boxW - renderW) * 0.5;
  final top = (boxH - renderH) * 0.5;
  final nx = ((rotX - left) / renderW).clamp(0.0, 1.0);
  final ny = ((rotY - top) / renderH).clamp(0.0, 1.0);
  return Offset(nx, ny);
}

/// Convert an ASCII character into its USB HID usage ID (`0x04..=0x38`) for
/// modified shortcut chords (e.g. latched `⌘` + `c` -> `Cmd+C`).
int? asciiCharToHidKeycode(String char) {
  if (char.isEmpty) return null;
  final lower = char.toLowerCase();
  final code = lower.codeUnitAt(0);
  if (code >= 0x61 && code <= 0x7A) {
    // 'a'..'z' -> 0x04..0x1D
    return 0x04 + (code - 0x61);
  }
  if (code >= 0x31 && code <= 0x39) {
    // '1'..'9' -> 0x1E..0x26
    return 0x1E + (code - 0x31);
  }
  return switch (lower) {
    '0' => 0x27,
    ' ' => 0x2C,
    '-' => 0x2D,
    '=' => 0x2E,
    '[' => 0x2F,
    ']' => 0x30,
    '\\' => 0x31,
    ';' => 0x33,
    '\'' => 0x34,
    '`' => 0x35,
    ',' => 0x36,
    '.' => 0x37,
    '/' => 0x38,
    '\n' => 0x28,
    '\t' => 0x2B,
    _ => null,
  };
}

/// Interactive touch & mouse gesture layer placed over the mirrored screen
/// ONLY when `REMOTE MODE` is enabled (`F-28`).
class RemoteScreenTouchSurface extends StatefulWidget {
  const RemoteScreenTouchSurface({
    super.key,
    required this.sink,
    required this.mode,
    required this.sensitivity,
    required this.dragLocked,
    required this.paneSize,
    required this.videoSize,
    required this.cover,
    required this.screenScale,
    required this.screenOffsetX,
    required this.screenOffsetY,
    required this.quarterTurns,
    required this.onPulse,
    required this.child,
  });

  final RemoteInputSink? sink;
  final RemotePointerMode mode;
  final double sensitivity;
  final bool dragLocked;
  final Size paneSize;
  final Size videoSize;
  final bool cover;
  final double screenScale;
  final double screenOffsetX;
  final double screenOffsetY;
  final int quarterTurns;
  final void Function(RemoteClickPulse pulse) onPulse;
  final Widget child;

  @override
  State<RemoteScreenTouchSurface> createState() =>
      _RemoteScreenTouchSurfaceState();
}

class _RemoteScreenTouchSurfaceState extends State<RemoteScreenTouchSurface> {
  final Map<int, Offset> _pointers = <int, Offset>{};
  final Map<int, Offset> _downPositions = <int, Offset>{};
  DateTime? _gestureStart;
  int _maxPointersInGesture = 0;
  double _totalMovePx = 0.0;
  bool _directDragging = false;
  bool _longPressTriggered = false;
  Timer? _longPressTimer;
  double _scrollAccumX = 0.0;
  double _scrollAccumY = 0.0;
  int _lastMouseButtons = 0;

  @override
  void dispose() {
    _longPressTimer?.cancel();
    super.dispose();
  }

  Offset _normFor(Offset localPos) => mapScreenTapToNormalized(
        localPosition: localPos,
        paneSize: widget.paneSize,
        videoSize: widget.videoSize,
        cover: widget.cover,
        screenScale: widget.screenScale,
        screenOffsetX: widget.screenOffsetX,
        screenOffsetY: widget.screenOffsetY,
        quarterTurns: widget.quarterTurns,
      );

  void _emitMoveRel(Offset delta) {
    final sink = widget.sink;
    if (sink == null) return;
    final speed = delta.distance;
    // Gentle pointer acceleration: tiny finger nudges stay 1px-accurate while
    // brisk swipes cross the whole laptop display in one thumb sweep.
    final accel = 1.0 + (speed / 28.0).clamp(0.0, 1.35);
    final baseW = math.max(widget.paneSize.width, 320.0);
    final baseH = math.max(widget.paneSize.height, 320.0);
    final dx = (delta.dx / baseW) * widget.sensitivity * accel;
    final dy = (delta.dy / baseH) * widget.sensitivity * accel;
    if (dx.abs() > 0.0001 || dy.abs() > 0.0001) {
      sink.sendMouseMoveRel(dx, dy);
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    final sink = widget.sink;
    if (event.kind == PointerDeviceKind.mouse) {
      if (sink != null) {
        final norm = _normFor(event.localPosition);
        sink.sendMouseMoveAbs(norm.dx, norm.dy);
        final changed = event.buttons ^ _lastMouseButtons;
        if ((changed & kPrimaryMouseButton) != 0) {
          sink.sendMouseButton('left', down: true);
        }
        if ((changed & kSecondaryMouseButton) != 0) {
          sink.sendMouseButton('right', down: true);
        }
        if ((changed & kMiddleMouseButton) != 0) {
          sink.sendMouseButton('middle', down: true);
        }
        _lastMouseButtons = event.buttons;
      }
      return;
    }

    if (_pointers.isEmpty) {
      _gestureStart = DateTime.now();
      _maxPointersInGesture = 0;
      _totalMovePx = 0.0;
      _directDragging = false;
      _longPressTriggered = false;
      _scrollAccumX = 0.0;
      _scrollAccumY = 0.0;
    }
    _pointers[event.pointer] = event.localPosition;
    _downPositions[event.pointer] = event.localPosition;
    _maxPointersInGesture = math.max(_maxPointersInGesture, _pointers.length);

    if (_pointers.length >= 2) {
      _longPressTimer?.cancel();
      if (_directDragging && sink != null) {
        _directDragging = false;
        sink.sendMouseButton('left', down: false);
      }
      return;
    }

    if (widget.mode == RemotePointerMode.directTouch && sink != null) {
      final pos = event.localPosition;
      _longPressTimer?.cancel();
      _longPressTimer = Timer(const Duration(milliseconds: 420), () {
        if (!mounted || _pointers.length != 1 || _totalMovePx > 12.0) return;
        _longPressTriggered = true;
        final norm = _normFor(pos);
        sink.sendMouseMoveAbs(norm.dx, norm.dy);
        sink.sendMouseClick('right');
        HapticFeedback.mediumImpact();
        widget.onPulse(RemoteClickPulse(
          position: pos,
          color: BrutalColors.magenta,
          label: 'R-CLICK',
        ));
      });
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    final sink = widget.sink;
    if (event.kind == PointerDeviceKind.mouse) {
      if (sink != null) {
        final norm = _normFor(event.localPosition);
        sink.sendMouseMoveAbs(norm.dx, norm.dy);
      }
      return;
    }

    final prev = _pointers[event.pointer];
    if (prev == null) return;
    final delta = event.localPosition - prev;
    _pointers[event.pointer] = event.localPosition;
    _totalMovePx += delta.distance;

    if (_totalMovePx > 10.0) {
      _longPressTimer?.cancel();
    }

    if (sink == null) return;

    // 2-finger drag = smooth vertical & horizontal scroll in BOTH modes!
    if (_pointers.length == 2) {
      _scrollAccumX += delta.dx * 0.9;
      _scrollAccumY += delta.dy * 0.9;
      final sx = _scrollAccumX.truncate();
      final sy = _scrollAccumY.truncate();
      if (sx != 0 || sy != 0) {
        _scrollAccumX -= sx;
        _scrollAccumY -= sy;
        sink.sendMouseScroll(sx, sy);
      }
      return;
    }

    if (_pointers.length != 1 || _longPressTriggered) return;

    if (widget.mode == RemotePointerMode.touchpad) {
      _emitMoveRel(delta);
    } else {
      final norm = _normFor(event.localPosition);
      if (!_directDragging && _totalMovePx > 10.0) {
        _directDragging = true;
        final start = _downPositions[event.pointer] ?? event.localPosition;
        final startNorm = _normFor(start);
        sink.sendMouseMoveAbs(startNorm.dx, startNorm.dy);
        if (!widget.dragLocked) {
          sink.sendMouseButton('left', down: true);
        }
      }
      if (_directDragging) {
        sink.sendMouseMoveAbs(norm.dx, norm.dy);
      }
    }
  }

  void _handlePointerHover(PointerHoverEvent event) {
    final sink = widget.sink;
    if (sink == null || event.kind != PointerDeviceKind.mouse) return;
    final norm = _normFor(event.localPosition);
    sink.sendMouseMoveAbs(norm.dx, norm.dy);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    final sink = widget.sink;
    if (sink == null) return;
    if (event is PointerScrollEvent) {
      final dx = (-event.scrollDelta.dx * 0.8).round();
      final dy = (-event.scrollDelta.dy * 0.8).round();
      if (dx != 0 || dy != 0) {
        sink.sendMouseScroll(dx, dy);
      }
    }
  }

  void _handlePointerUpOrCancel(PointerEvent event, {required bool cancelled}) {
    final sink = widget.sink;
    if (event.kind == PointerDeviceKind.mouse) {
      if (sink != null) {
        final released = _lastMouseButtons & ~event.buttons;
        if ((released & kPrimaryMouseButton) != 0) {
          sink.sendMouseButton('left', down: false);
        }
        if ((released & kSecondaryMouseButton) != 0) {
          sink.sendMouseButton('right', down: false);
        }
        if ((released & kMiddleMouseButton) != 0) {
          sink.sendMouseButton('middle', down: false);
        }
        _lastMouseButtons = event.buttons;
      }
      return;
    }

    final downPos = _downPositions.remove(event.pointer) ?? event.localPosition;
    _pointers.remove(event.pointer);
    _longPressTimer?.cancel();

    if (_pointers.isNotEmpty) return;

    if (_directDragging && sink != null) {
      _directDragging = false;
      if (!widget.dragLocked) {
        sink.sendMouseButton('left', down: false);
      }
      return;
    }

    if (cancelled || _longPressTriggered || sink == null) return;

    final elapsedMs = _gestureStart == null
        ? 999
        : DateTime.now().difference(_gestureStart!).inMilliseconds;
    final isTap = elapsedMs <= 280 && _totalMovePx <= 14.0;
    if (!isTap) return;

    if (_maxPointersInGesture == 1) {
      if (widget.mode == RemotePointerMode.directTouch) {
        final norm = _normFor(downPos);
        sink.sendMouseMoveAbs(norm.dx, norm.dy);
      }
      sink.sendMouseClick('left');
      HapticFeedback.selectionClick();
      widget.onPulse(RemoteClickPulse(
        position: downPos,
        color: BrutalColors.yellow,
        label: 'L-CLICK',
      ));
    } else if (_maxPointersInGesture == 2) {
      if (widget.mode == RemotePointerMode.directTouch) {
        final norm = _normFor(downPos);
        sink.sendMouseMoveAbs(norm.dx, norm.dy);
      }
      sink.sendMouseClick('right');
      HapticFeedback.lightImpact();
      widget.onPulse(RemoteClickPulse(
        position: downPos,
        color: BrutalColors.magenta,
        label: 'R-CLICK',
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerHover: _handlePointerHover,
      onPointerSignal: _handlePointerSignal,
      onPointerUp: (e) => _handlePointerUpOrCancel(e, cancelled: false),
      onPointerCancel: (e) => _handlePointerUpOrCancel(e, cancelled: true),
      child: widget.child,
    );
  }
}

/// Dedicated bottom Virtual Trackpad + Scroll Strip + Physical-Feel 3-Button
/// Mouse Bar so users on small screens (e.g. iPhone SE) can steer the cursor
/// without their finger covering the laptop screen above.
class VirtualTrackpadDrawer extends StatefulWidget {
  const VirtualTrackpadDrawer({
    super.key,
    required this.sink,
    required this.sensitivity,
    required this.dragLocked,
    required this.onToggleDragLock,
    required this.onClose,
  });

  final RemoteInputSink? sink;
  final double sensitivity;
  final bool dragLocked;
  final VoidCallback onToggleDragLock;
  final VoidCallback onClose;

  @override
  State<VirtualTrackpadDrawer> createState() => _VirtualTrackpadDrawerState();
}

class _VirtualTrackpadDrawerState extends State<VirtualTrackpadDrawer> {
  final Map<int, Offset> _pointers = <int, Offset>{};
  DateTime? _start;
  int _maxPointers = 0;
  double _movedPx = 0.0;
  double _scrollAccumX = 0.0;
  double _scrollAccumY = 0.0;
  double _stripScrollAccum = 0.0;
  bool _leftHeld = false;
  bool _rightHeld = false;

  void _onPadDown(PointerDownEvent e) {
    if (_pointers.isEmpty) {
      _start = DateTime.now();
      _maxPointers = 0;
      _movedPx = 0.0;
      _scrollAccumX = 0.0;
      _scrollAccumY = 0.0;
    }
    _pointers[e.pointer] = e.localPosition;
    _maxPointers = math.max(_maxPointers, _pointers.length);
  }

  void _onPadMove(PointerMoveEvent e, Size size) {
    final prev = _pointers[e.pointer];
    if (prev == null) return;
    final delta = e.localPosition - prev;
    _pointers[e.pointer] = e.localPosition;
    _movedPx += delta.distance;

    final sink = widget.sink;
    if (sink == null) return;

    if (_pointers.length == 2) {
      _scrollAccumX += delta.dx * 1.1;
      _scrollAccumY += delta.dy * 1.1;
      final sx = _scrollAccumX.truncate();
      final sy = _scrollAccumY.truncate();
      if (sx != 0 || sy != 0) {
        _scrollAccumX -= sx;
        _scrollAccumY -= sy;
        sink.sendMouseScroll(sx, sy);
      }
      return;
    }

    if (_pointers.length == 1) {
      final accel = 1.0 + (delta.distance / 22.0).clamp(0.0, 1.5);
      final dx = (delta.dx / math.max(size.width, 220.0)) *
          widget.sensitivity *
          1.25 *
          accel;
      final dy = (delta.dy / math.max(size.height, 140.0)) *
          widget.sensitivity *
          0.85 *
          accel;
      if (dx.abs() > 0.0001 || dy.abs() > 0.0001) {
        sink.sendMouseMoveRel(dx, dy);
      }
    }
  }

  void _onPadUp(PointerEvent e, {required bool cancelled}) {
    _pointers.remove(e.pointer);
    if (_pointers.isNotEmpty || cancelled) return;
    final sink = widget.sink;
    if (sink == null) return;
    final ms = _start == null
        ? 999
        : DateTime.now().difference(_start!).inMilliseconds;
    if (ms <= 260 && _movedPx <= 12.0) {
      if (_maxPointers == 1) {
        sink.sendMouseClick('left');
        HapticFeedback.selectionClick();
      } else if (_maxPointers == 2) {
        sink.sendMouseClick('right');
        HapticFeedback.lightImpact();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return BrutalCard(
      color: BrutalColors.paper,
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.mouse, size: 15, color: BrutalColors.ink),
              const SizedBox(width: 6),
              Text(
                'VIRTUAL TRACKPAD & MOUSE',
                style: BrutalTokens.mono.copyWith(fontSize: 11),
              ),
              const Spacer(),
              GestureDetector(
                onTap: widget.onClose,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: BrutalColors.magenta,
                    border: Border.all(color: BrutalColors.ink, width: 2),
                    borderRadius:
                        const BorderRadius.all(BrutalTokens.radiusBadge),
                  ),
                  child: Text(
                    '✕ TUTUP',
                    style: BrutalTokens.mono.copyWith(
                      color: BrutalColors.white,
                      fontSize: 10,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 138,
            child: Row(
              children: [
                // Trackpad touch area
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = constraints.biggest;
                      return Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: _onPadDown,
                        onPointerMove: (e) => _onPadMove(e, size),
                        onPointerUp: (e) => _onPadUp(e, cancelled: false),
                        onPointerCancel: (e) => _onPadUp(e, cancelled: true),
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFF15151C),
                            border: Border.all(
                              color: widget.dragLocked
                                  ? BrutalColors.mint
                                  : BrutalColors.ink,
                              width: 3,
                            ),
                            borderRadius: const BorderRadius.all(
                                BrutalTokens.radiusCard),
                          ),
                          child: CustomPaint(
                            painter: _DotGridPainter(),
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.all(10),
                                child: Text(
                                  widget.dragLocked
                                      ? 'DRAG AKTIF — GESER UNTUK MENARIK'
                                      : '1 JARI: GERAK / TAP KLIK\n2 JARI: KLIK KANAN / SCROLL',
                                  textAlign: TextAlign.center,
                                  style: BrutalTokens.mono.copyWith(
                                    color: widget.dragLocked
                                        ? BrutalColors.mint
                                        : BrutalColors.white
                                            .withValues(alpha: 0.55),
                                    fontSize: 10.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 6),
                // Dedicated vertical scroll wheel strip (thumb-friendly!)
                SizedBox(
                  width: 44,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerMove: (e) {
                      final sink = widget.sink;
                      if (sink == null) return;
                      _stripScrollAccum += e.delta.dy * 1.4;
                      final sy = _stripScrollAccum.truncate();
                      if (sy != 0) {
                        _stripScrollAccum -= sy;
                        sink.sendMouseScroll(0, sy);
                      }
                    },
                    child: Container(
                      decoration: BoxDecoration(
                        color: BrutalColors.paperAlt,
                        border: Border.all(color: BrutalColors.ink, width: 3),
                        borderRadius:
                            const BorderRadius.all(BrutalTokens.radiusCard),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          InkWell(
                            onTap: () => widget.sink?.sendMouseScroll(0, 48),
                            child: const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: Icon(Icons.keyboard_arrow_up,
                                  size: 20, color: BrutalColors.ink),
                            ),
                          ),
                          RotatedBox(
                            quarterTurns: 3,
                            child: Text(
                              'SCROLL',
                              style: BrutalTokens.mono.copyWith(fontSize: 9.5),
                            ),
                          ),
                          InkWell(
                            onTap: () => widget.sink?.sendMouseScroll(0, -48),
                            child: const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: Icon(Icons.keyboard_arrow_down,
                                  size: 20, color: BrutalColors.ink),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          // Hardware-style L / DRAG / M / R mouse buttons supporting real press-and-hold!
          Row(
            children: [
              Expanded(
                flex: 3,
                child: _HoldableMouseButton(
                  label: 'L-CLICK',
                  active: _leftHeld || widget.dragLocked,
                  fill: BrutalColors.yellow,
                  onDown: () {
                    setState(() => _leftHeld = true);
                    HapticFeedback.selectionClick();
                    widget.sink?.sendMouseButton('left', down: true);
                  },
                  onUp: () {
                    setState(() => _leftHeld = false);
                    if (!widget.dragLocked) {
                      widget.sink?.sendMouseButton('left', down: false);
                    }
                  },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 2,
                child: BrutalButton(
                  label: widget.dragLocked ? 'DRAG ON' : 'DRAG',
                  small: true,
                  expanded: true,
                  variant: widget.dragLocked
                      ? BrutalVariant.mint
                      : BrutalVariant.ghost,
                  onPressed: widget.onToggleDragLock,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 2,
                child: BrutalButton(
                  label: 'MID',
                  small: true,
                  expanded: true,
                  variant: BrutalVariant.ghost,
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    widget.sink?.sendMouseClick('middle');
                  },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 3,
                child: _HoldableMouseButton(
                  label: 'R-CLICK',
                  active: _rightHeld,
                  fill: BrutalColors.blue,
                  onDown: () {
                    setState(() => _rightHeld = true);
                    HapticFeedback.lightImpact();
                    widget.sink?.sendMouseButton('right', down: true);
                  },
                  onUp: () {
                    setState(() => _rightHeld = false);
                    widget.sink?.sendMouseButton('right', down: false);
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Mouse button that emits real press-down / release-up events so users can
/// hold L-CLICK with one thumb while sliding the Virtual Trackpad with the other.
class _HoldableMouseButton extends StatelessWidget {
  const _HoldableMouseButton({
    required this.label,
    required this.active,
    required this.fill,
    required this.onDown,
    required this.onUp,
  });

  final String label;
  final bool active;
  final Color fill;
  final VoidCallback onDown;
  final VoidCallback onUp;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => onDown(),
      onPointerUp: (_) => onUp(),
      onPointerCancel: (_) => onUp(),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 50),
        transform: active
            ? Matrix4.translationValues(2, 2, 0)
            : Matrix4.identity(),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        decoration: BoxDecoration(
          color: active ? BrutalColors.mint : fill,
          border: Border.all(color: BrutalColors.ink, width: 3),
          borderRadius: const BorderRadius.all(BrutalTokens.radiusCard),
          boxShadow: active ? const [] : BrutalTokens.elevated,
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: BrutalTokens.mono.copyWith(
            fontSize: 11.5,
            color: BrutalColors.ink,
          ),
        ),
      ),
    );
  }
}

/// Real soft-keyboard bridge (`F-29`): every character & Backspace pressed on
/// the phone keyboard streams directly to the host, plus modifier latches
/// (`CTRL`, `ALT`, `⌘/WIN`, `SHIFT`) and 1-tap `PASTE HP`.
class RemoteVirtualKeyboardBar extends StatefulWidget {
  const RemoteVirtualKeyboardBar({
    super.key,
    required this.sink,
    required this.isMacHost,
    required this.onClose,
  });

  final RemoteInputSink? sink;
  final bool isMacHost;
  final VoidCallback onClose;

  @override
  State<RemoteVirtualKeyboardBar> createState() =>
      _RemoteVirtualKeyboardBarState();
}

class _RemoteVirtualKeyboardBarState extends State<RemoteVirtualKeyboardBar> {
  static const String _sentinel = '\u200B';
  late final TextEditingController _controller;
  final FocusNode _focusNode = FocusNode();
  bool _ctrl = false;
  bool _alt = false;
  bool _meta = false;
  bool _shift = false;
  bool _syncing = false;

  bool get _hasModifier => _ctrl || _alt || _meta || _shift;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _sentinel);
    _controller.selection = const TextSelection.collapsed(offset: 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _resetField() {
    _syncing = true;
    _controller.value = const TextEditingValue(
      text: _sentinel,
      selection: TextSelection.collapsed(offset: 1),
    );
    _syncing = false;
  }

  void _onChanged(String value) {
    if (_syncing) return;
    final sink = widget.sink;
    if (value.isEmpty) {
      // User pressed Backspace over the sentinel!
      sink?.sendShortcut('backspace');
      _resetField();
      return;
    }
    final typed = value.replaceAll(_sentinel, '');
    if (typed.isEmpty) {
      _resetField();
      return;
    }

    if (_hasModifier && typed.length == 1) {
      final hid = asciiCharToHidKeycode(typed);
      if (hid != null) {
        sink?.sendKeyTap(
          hid,
          ctrl: _ctrl,
          shift: _shift,
          alt: _alt,
          meta: _meta,
        );
      } else {
        sink?.sendText(typed);
      }
      setState(() {
        _ctrl = false;
        _alt = false;
        _meta = false;
        _shift = false;
      });
    } else {
      sink?.sendText(typed);
    }
    _resetField();
  }

  Future<void> _pastePhoneClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty) {
      widget.sink?.sendText(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final metaLabel = widget.isMacHost ? '⌘ CMD' : 'WIN';
    final altLabel = widget.isMacHost ? 'OPT' : 'ALT';
    return BrutalCard(
      color: BrutalColors.paper,
      padding: const EdgeInsets.all(10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.send,
                  onChanged: _onChanged,
                  onSubmitted: (_) {
                    widget.sink?.sendShortcut('enter');
                    _resetField();
                    _focusNode.requestFocus();
                  },
                  style: BrutalTokens.mono.copyWith(fontSize: 13),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: BrutalColors.white,
                    hintText: _hasModifier
                        ? 'Ketik 1 huruf untuk kombinasi tombol...'
                        : 'Ketik langsung ke laptop...',
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 9),
                    enabledBorder: const OutlineInputBorder(
                      borderRadius: BorderRadius.all(BrutalTokens.radiusCard),
                      borderSide: BorderSide(color: BrutalColors.ink, width: 2.5),
                    ),
                    focusedBorder: const OutlineInputBorder(
                      borderRadius: BorderRadius.all(BrutalTokens.radiusCard),
                      borderSide: BorderSide(color: BrutalColors.blue, width: 3),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              BrutalButton(
                label: '⌫',
                small: true,
                variant: BrutalVariant.ghost,
                onPressed: () => widget.sink?.sendShortcut('backspace'),
              ),
              const SizedBox(width: 6),
              BrutalButton(
                label: '↵',
                small: true,
                variant: BrutalVariant.mint,
                onPressed: () => widget.sink?.sendShortcut('enter'),
              ),
              const SizedBox(width: 6),
              BrutalButton(
                label: '✕',
                small: true,
                variant: BrutalVariant.danger,
                onPressed: widget.onClose,
              ),
            ],
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                BrutalButton(
                  label: 'CTRL',
                  small: true,
                  variant:
                      _ctrl ? BrutalVariant.primary : BrutalVariant.ghost,
                  onPressed: () => setState(() => _ctrl = !_ctrl),
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: altLabel,
                  small: true,
                  variant: _alt ? BrutalVariant.primary : BrutalVariant.ghost,
                  onPressed: () => setState(() => _alt = !_alt),
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: metaLabel,
                  small: true,
                  variant:
                      _meta ? BrutalVariant.primary : BrutalVariant.ghost,
                  onPressed: () => setState(() => _meta = !_meta),
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'SHIFT',
                  small: true,
                  variant:
                      _shift ? BrutalVariant.primary : BrutalVariant.ghost,
                  onPressed: () => setState(() => _shift = !_shift),
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'PASTE HP',
                  small: true,
                  variant: BrutalVariant.blue,
                  onPressed: _pastePhoneClipboard,
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'ESC',
                  small: true,
                  variant: BrutalVariant.ghost,
                  onPressed: () => widget.sink?.sendShortcut('escape'),
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'TAB',
                  small: true,
                  variant: BrutalVariant.ghost,
                  onPressed: () => widget.sink?.sendShortcut('tab'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Expandable OS Quick Keys + Arrow D-Pad + Host Zoom drawer (`F-29`).
class RemoteQuickKeysDrawer extends StatelessWidget {
  const RemoteQuickKeysDrawer({
    super.key,
    required this.sink,
    required this.isMacHost,
    required this.hostZoom,
    required this.hostFollowCursor,
    required this.onAdjustHostZoom,
    required this.onToggleHostFollow,
    required this.onClose,
  });

  final RemoteInputSink? sink;
  final bool isMacHost;
  final double hostZoom;
  final bool hostFollowCursor;
  final void Function(double delta) onAdjustHostZoom;
  final VoidCallback onToggleHostFollow;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final quickPairs = <(String, String)>[
      ('ESC', 'escape'),
      ('TAB', 'tab'),
      (isMacHost ? '⌘+TAB' : 'ALT+TAB', 'alt_tab'),
      (isMacHost ? '⌘ SPACE' : 'WIN', 'spotlight'),
      ('COPY', 'copy'),
      ('PASTE', 'paste'),
      ('CUT', 'cut'),
      ('UNDO', 'undo'),
      ('REDO', 'redo'),
      ('ALL', 'select_all'),
      (isMacHost ? '⌘+W' : 'ALT+F4', 'close_window'),
      ('F11', 'fullscreen'),
      ('DEL', 'delete'),
      ('HOME', 'home'),
      ('END', 'end'),
      ('PGUP', 'page_up'),
      ('PGDN', 'page_down'),
      ('VOL−', 'volume_down'),
      ('MUTE', 'volume_mute'),
      ('VOL+', 'volume_up'),
    ];

    return BrutalCard(
      color: BrutalColors.paper,
      padding: const EdgeInsets.all(10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                isMacHost ? 'OS QUICK KEYS (MACOS)' : 'OS QUICK KEYS',
                style: BrutalTokens.mono.copyWith(fontSize: 11),
              ),
              const Spacer(),
              BrutalButton(
                label: '− ZOOM',
                small: true,
                variant: BrutalVariant.ghost,
                onPressed: () => onAdjustHostZoom(-0.5),
              ),
              const SizedBox(width: 4),
              BrutalButton(
                label: '${hostZoom.toStringAsFixed(1)}×',
                small: true,
                variant: hostZoom > 1.01
                    ? BrutalVariant.primary
                    : BrutalVariant.ghost,
                onPressed: () => onAdjustHostZoom(0),
              ),
              const SizedBox(width: 4),
              BrutalButton(
                label: '+ ZOOM',
                small: true,
                variant: BrutalVariant.primary,
                onPressed: () => onAdjustHostZoom(0.5),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: onClose,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: BrutalColors.magenta,
                    border: Border.all(color: BrutalColors.ink, width: 2),
                    borderRadius:
                        const BorderRadius.all(BrutalTokens.radiusBadge),
                  ),
                  child: Text(
                    '✕',
                    style: BrutalTokens.mono.copyWith(
                      color: BrutalColors.white,
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Arrow D-Pad + Enter/Backspace + Follow-Cursor quick bar
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final item in const <(String, String)>[
                  ('←', 'arrow_left'),
                  ('↑', 'arrow_up'),
                  ('↓', 'arrow_down'),
                  ('→', 'arrow_right'),
                  ('ENTER', 'enter'),
                  ('BS ⌫', 'backspace'),
                ]) ...[
                  BrutalButton(
                    label: item.$1,
                    small: true,
                    variant: item.$1 == 'ENTER'
                        ? BrutalVariant.mint
                        : BrutalVariant.blue,
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      sink?.sendShortcut(item.$2);
                    },
                  ),
                  const SizedBox(width: 5),
                ],
                BrutalButton(
                  label: hostFollowCursor ? 'FOLLOW: ON' : 'FOLLOW: OFF',
                  small: true,
                  variant: hostFollowCursor
                      ? BrutalVariant.mint
                      : BrutalVariant.ghost,
                  onPressed: onToggleHostFollow,
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              for (final pair in quickPairs)
                BrutalButton(
                  label: pair.$1,
                  small: true,
                  variant: pair.$2 == 'close_window'
                      ? BrutalVariant.danger
                      : BrutalVariant.ghost,
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    sink?.sendShortcut(pair.$2);
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Compact 2-row Neobrutalism Remote Desktop Control Dock shown when
/// `REMOTE MODE` is active so maximum screen area stays visible on phones.
class RemoteControlDock extends StatelessWidget {
  const RemoteControlDock({
    super.key,
    required this.sink,
    required this.pointerMode,
    required this.sensitivity,
    required this.dragLocked,
    required this.trackpadOpen,
    required this.keyboardOpen,
    required this.quickKeysOpen,
    required this.hostInputEnabled,
    required this.hostAccessibilityGranted,
    required this.isMacHost,
    required this.onTogglePointerMode,
    required this.onCycleSensitivity,
    required this.onToggleDragLock,
    required this.onToggleTrackpad,
    required this.onToggleKeyboard,
    required this.onToggleQuickKeys,
    required this.onShowAccessibilityHelp,
    required this.onExitRemoteMode,
  });

  final RemoteInputSink? sink;
  final RemotePointerMode pointerMode;
  final double sensitivity;
  final bool dragLocked;
  final bool trackpadOpen;
  final bool keyboardOpen;
  final bool quickKeysOpen;
  final bool hostInputEnabled;
  final bool hostAccessibilityGranted;
  final bool isMacHost;
  final VoidCallback onTogglePointerMode;
  final VoidCallback onCycleSensitivity;
  final VoidCallback onToggleDragLock;
  final VoidCallback onToggleTrackpad;
  final VoidCallback onToggleKeyboard;
  final VoidCallback onToggleQuickKeys;
  final VoidCallback onShowAccessibilityHelp;
  final VoidCallback onExitRemoteMode;

  @override
  Widget build(BuildContext context) {
    final sensLabel = '${sensitivity.toStringAsFixed(1)}×';
    return BrutalCard(
      color: BrutalColors.paper,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!hostAccessibilityGranted || !hostInputEnabled) ...[
            GestureDetector(
              onTap: onShowAccessibilityHelp,
              child: Container(
                margin: const EdgeInsets.only(bottom: 7),
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: !hostInputEnabled
                      ? BrutalColors.magenta
                      : BrutalColors.orange,
                  border: Border.all(color: BrutalColors.ink, width: 2),
                  borderRadius:
                      const BorderRadius.all(BrutalTokens.radiusBadge),
                ),
                child: Text(
                  !hostInputEnabled
                      ? '🔒 INPUT DIBLOKIR DI HOST — AKTIFKAN DI APP LAPTOP'
                      : (isMacHost
                          ? '⚠ IZIN ACCESSIBILITY MAC BELUM AKTIF (TAP UNTUK CARA)'
                          : '⚠ IZIN INPUT HOST BELUM AKTIF (TAP UNTUK CARA)'),
                  style: BrutalTokens.mono.copyWith(
                    fontSize: 10,
                    color: !hostInputEnabled
                        ? BrutalColors.white
                        : BrutalColors.ink,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ],
          // Row 1: Instant Virtual Mouse Actions (L-Click, 2x, Drag, Mid, R-Click, Scroll)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                BrutalButton(
                  label: 'L-CLICK',
                  small: true,
                  variant: BrutalVariant.primary,
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    sink?.sendMouseClick('left');
                  },
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: '2×',
                  small: true,
                  variant: BrutalVariant.primary,
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    sink?.sendDoubleClick();
                  },
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: dragLocked ? 'DRAG ON' : 'DRAG',
                  small: true,
                  variant:
                      dragLocked ? BrutalVariant.mint : BrutalVariant.ghost,
                  onPressed: onToggleDragLock,
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'R-CLICK',
                  small: true,
                  variant: BrutalVariant.blue,
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    sink?.sendMouseClick('right');
                  },
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'MID',
                  small: true,
                  variant: BrutalVariant.ghost,
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    sink?.sendMouseClick('middle');
                  },
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: '▲',
                  small: true,
                  variant: BrutalVariant.ghost,
                  onPressed: () => sink?.sendMouseScroll(0, 60),
                ),
                const SizedBox(width: 4),
                BrutalButton(
                  label: '▼',
                  small: true,
                  variant: BrutalVariant.ghost,
                  onPressed: () => sink?.sendMouseScroll(0, -60),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          // Row 2: Mode, Virtual Trackpad, Keyboard, Quick Keys, Sensitivity, Studio Lock
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                BrutalButton(
                  label: pointerMode == RemotePointerMode.touchpad
                      ? 'TOUCHPAD'
                      : 'DIRECT',
                  icon: pointerMode == RemotePointerMode.touchpad
                      ? Icons.touch_app
                      : Icons.ads_click,
                  small: true,
                  variant: BrutalVariant.mint,
                  onPressed: onTogglePointerMode,
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'PAD',
                  icon: Icons.mouse,
                  small: true,
                  variant: trackpadOpen
                      ? BrutalVariant.primary
                      : BrutalVariant.ghost,
                  onPressed: onToggleTrackpad,
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'KEYB',
                  icon: Icons.keyboard,
                  small: true,
                  variant: keyboardOpen
                      ? BrutalVariant.primary
                      : BrutalVariant.ghost,
                  onPressed: onToggleKeyboard,
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'KEYS',
                  icon: Icons.bolt,
                  small: true,
                  variant: quickKeysOpen
                      ? BrutalVariant.primary
                      : BrutalVariant.ghost,
                  onPressed: onToggleQuickKeys,
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'SENS $sensLabel',
                  small: true,
                  variant: BrutalVariant.ghost,
                  onPressed: onCycleSensitivity,
                ),
                const SizedBox(width: 5),
                BrutalButton(
                  label: 'LOCK',
                  icon: Icons.lock,
                  small: true,
                  variant: BrutalVariant.danger,
                  onPressed: onExitRemoteMode,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DotGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = BrutalColors.white.withValues(alpha: 0.14)
      ..strokeWidth = 1.5;
    const step = 20.0;
    for (double y = step; y < size.height; y += step) {
      for (double x = step; x < size.width; x += step) {
        canvas.drawCircle(Offset(x, y), 1.1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
