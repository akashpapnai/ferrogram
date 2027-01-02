import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Adds a mobile-style left-edge press-and-hold hint for opening a navigation
/// [Drawer].
///
/// - Touching and holding briefly near the left edge displays a subtle peek
///   handle and accent edge indicator at the finger's vertical position.
/// - Dragging right while holding smoothly pulls the hint out; once past
///   [openThreshold], [onOpenDrawer] is triggered.
/// - Releasing early or scrolling vertically cancels cleanly without fighting
///   list scrolling or taps.
class DrawerEdgePeek extends StatefulWidget {
  const DrawerEdgePeek({
    super.key,
    required this.enabled,
    required this.onOpenDrawer,
    required this.child,
    this.edgeWidth = 28.0,
    this.holdDuration = const Duration(milliseconds: 160),
    this.openThreshold = 64.0,
  });

  final bool enabled;
  final VoidCallback onOpenDrawer;
  final Widget child;
  final double edgeWidth;
  final Duration holdDuration;
  final double openThreshold;

  @override
  State<DrawerEdgePeek> createState() => _DrawerEdgePeekState();
}

class _DrawerEdgePeekState extends State<DrawerEdgePeek>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animCtrl;
  Timer? _holdTimer;

  int? _activePointer;
  Offset? _startPos;
  double _anchorY = 0;
  double _pullDx = 0;
  bool _hintActive = false;
  bool _triggered = false;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 170),
    );
  }

  @override
  void didUpdateWidget(covariant DrawerEdgePeek oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      _reset(immediate: true);
    }
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _animCtrl.dispose();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!widget.enabled || _activePointer != null) return;
    // Ignore mouse right-click / stylus secondary buttons.
    if (event.buttons != 0 && (event.buttons & 1) == 0) return;

    final leftInset = MediaQuery.of(context).padding.left;
    final hitZone = widget.edgeWidth + leftInset;
    if (event.localPosition.dx > hitZone) return;

    _activePointer = event.pointer;
    _startPos = event.localPosition;
    _anchorY = event.localPosition.dy;
    _pullDx = 0;
    _triggered = false;

    _holdTimer?.cancel();
    _holdTimer = Timer(widget.holdDuration, () {
      if (!mounted || _activePointer != event.pointer || _triggered) return;
      _activateHint();
    });
  }

  void _activateHint() {
    if (_hintActive) return;
    setState(() => _hintActive = true);
    _animCtrl.forward();
    unawaited(HapticFeedback.selectionClick());
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!widget.enabled || event.pointer != _activePointer || _triggered) {
      return;
    }
    final start = _startPos;
    if (start == null) return;

    final dx = event.localPosition.dx - start.dx;
    final dy = event.localPosition.dy - start.dy;

    // Cancel cleanly if the user is scrolling vertically before the hint shows.
    if (!_hintActive && dy.abs() > 18 && dy.abs() > dx.abs() * 1.15) {
      _reset();
      return;
    }

    // Also reveal the hint right away if the user starts pulling inward.
    if (!_hintActive && dx > 12 && dx > dy.abs()) {
      _holdTimer?.cancel();
      _activateHint();
    }

    if (!_hintActive) return;

    final clampedDx = dx < 0 ? 0.0 : dx;
    setState(() {
      _pullDx = clampedDx;
      _anchorY = event.localPosition.dy;
    });

    if (clampedDx >= widget.openThreshold) {
      _triggered = true;
      unawaited(HapticFeedback.lightImpact());
      _reset(immediate: true);
      widget.onOpenDrawer();
    }
  }

  void _onPointerUpOrCancel(PointerEvent event) {
    if (event.pointer != _activePointer) return;
    _reset();
  }

  void _reset({bool immediate = false}) {
    _holdTimer?.cancel();
    _holdTimer = null;
    _activePointer = null;
    _startPos = null;
    _pullDx = 0;

    if (!_hintActive) return;

    if (immediate) {
      _animCtrl.value = 0;
      if (mounted) {
        setState(() => _hintActive = false);
      } else {
        _hintActive = false;
      }
      return;
    }

    _animCtrl.reverse().whenComplete(() {
      if (mounted && _activePointer == null && _hintActive) {
        setState(() => _hintActive = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final progress = (_pullDx / widget.openThreshold).clamp(0.0, 1.0);
    // Smooth rubber-band extension past the initial peek tab.
    final visualPull = _pullDx <= 0
        ? 0.0
        : widget.openThreshold * (1 - math.exp(-_pullDx / widget.openThreshold));

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUpOrCancel,
      onPointerCancel: _onPointerUpOrCancel,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          if (_hintActive)
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _animCtrl,
                  builder: (context, _) {
                    final reveal = Curves.easeOutCubic.transform(_animCtrl.value);
                    final scrimAlpha = (0.04 + 0.14 * progress) * reveal;
                    final edgeBarWidth = (4.0 + 18.0 * visualPull / widget.openThreshold) * reveal;
                    final handleWidth = (36.0 + 26.0 * progress) * reveal;
                    final handleHeight = 76.0 - 12.0 * progress;
                    final maxH = MediaQuery.of(context).size.height;
                    final clampedY = _anchorY.clamp(
                      handleHeight * 0.65,
                      math.max(handleHeight * 0.65, maxH - handleHeight * 1.6),
                    );
                    final pillSurface = isDark
                        ? Color.alphaBlend(
                            primary.withValues(alpha: 0.24),
                            theme.colorScheme.surfaceContainerHighest,
                          )
                        : Color.alphaBlend(
                            primary.withValues(alpha: 0.14),
                            theme.colorScheme.surface,
                          );

                    return Stack(
                      children: [
                        // Subtle edge scrim hinting the drawer is ready to pull.
                        Positioned.fill(
                          child: ColoredBox(
                            color: Colors.black.withValues(alpha: scrimAlpha),
                          ),
                        ),
                        // Glowing vertical rail anchored to the left edge.
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          width: edgeBarWidth,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                colors: [
                                  primary.withValues(
                                    alpha: (0.34 + 0.22 * progress) * reveal,
                                  ),
                                  primary.withValues(alpha: 0.0),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // Tactile rounded peek tab tracking finger height & pull.
                        Positioned(
                          left: 0,
                          top: clampedY - handleHeight / 2,
                          child: Container(
                            width: handleWidth + visualPull * 0.28,
                            height: handleHeight,
                            decoration: BoxDecoration(
                              color: pillSurface.withValues(
                                alpha: (0.94 * reveal).clamp(0.0, 1.0),
                              ),
                              borderRadius: const BorderRadius.horizontal(
                                right: Radius.circular(24),
                              ),
                              border: Border.all(
                                color: primary.withValues(
                                  alpha: (0.35 + 0.35 * progress) * reveal,
                                ),
                                width: 1.2,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: (isDark ? 0.42 : 0.18) * reveal,
                                  ),
                                  blurRadius: 16,
                                  offset: const Offset(3, 4),
                                ),
                              ],
                            ),
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 6),
                            child: Opacity(
                              opacity: reveal,
                              child: Icon(
                                progress > 0.65
                                    ? Icons.menu_open_rounded
                                    : Icons.chevron_right_rounded,
                                size: 22 + 4 * progress,
                                color: primary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}
