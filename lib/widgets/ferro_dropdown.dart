import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class FerroDropdownOption<T> {
  const FerroDropdownOption({
    required this.value,
    required this.label,
    this.icon,
    this.subtitle,
  });

  final T value;
  final String label;
  final IconData? icon;
  final String? subtitle;
}

/// Sleek pill-triggered dropdown matching FerroGram's elevated card aesthetic.
class FerroDropdown<T> extends StatefulWidget {
  const FerroDropdown({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.minMenuWidth = 196,
    this.maxMenuWidth = 260,
    this.compact = false,
  });

  final T value;
  final List<FerroDropdownOption<T>> options;
  final ValueChanged<T> onChanged;
  final double minMenuWidth;
  final double maxMenuWidth;
  final bool compact;

  @override
  State<FerroDropdown<T>> createState() => _FerroDropdownState<T>();
}

class _FerroDropdownState<T> extends State<FerroDropdown<T>> {
  final GlobalKey _triggerKey = GlobalKey();
  bool _hovered = false;
  bool _open = false;

  FerroDropdownOption<T> get _selectedOption {
    for (final opt in widget.options) {
      if (opt.value == widget.value) return opt;
    }
    return widget.options.first;
  }

  Future<void> _openMenu() async {
    final obj = _triggerKey.currentContext?.findRenderObject();
    if (obj is! RenderBox || !obj.hasSize || !obj.attached) return;
    final topLeft = obj.localToGlobal(Offset.zero);
    final triggerRect = topLeft & obj.size;

    setState(() => _open = true);
    final result = await Navigator.of(context, rootNavigator: false).push<T>(
      _FerroDropdownRoute<T>(
        triggerRect: triggerRect,
        options: widget.options,
        selectedValue: widget.value,
        minWidth: widget.minMenuWidth,
        maxWidth: widget.maxMenuWidth,
      ),
    );
    if (!mounted) return;
    setState(() => _open = false);
    if (result != null && result != widget.value) {
      widget.onChanged(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final selected = _selectedOption;
    final accent = theme.colorScheme.primary;

    final bg = _open
        ? Color.alphaBlend(
            accent.withValues(alpha: isDark ? 0.14 : 0.08),
            theme.colorScheme.surfaceContainerHighest,
          )
        : (_hovered
            ? Color.alphaBlend(
                theme.colorScheme.onSurface.withValues(alpha: isDark ? 0.06 : 0.04),
                theme.colorScheme.surfaceContainerHighest,
              )
            : theme.colorScheme.surfaceContainerHighest);

    final borderColor = _open
        ? accent.withValues(alpha: 0.72)
        : (_hovered
            ? theme.colorScheme.onSurface.withValues(alpha: isDark ? 0.28 : 0.2)
            : theme.colorScheme.outline.withValues(alpha: isDark ? 0.9 : 1.0));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: _triggerKey,
        onTap: _openMenu,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          padding: EdgeInsets.symmetric(
            horizontal: widget.compact ? 10 : 12,
            vertical: widget.compact ? 6 : 8,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: borderColor,
              width: _open ? 1.3 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (selected.icon != null) ...[
                Icon(
                  selected.icon,
                  size: 16,
                  color: _open
                      ? accent
                      : theme.colorScheme.onSurface.withValues(alpha: 0.72),
                ),
                const SizedBox(width: 7),
              ],
              Text(
                selected.label,
                style: (widget.compact
                        ? theme.textTheme.labelSmall
                        : theme.textTheme.labelMedium)
                    ?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: _open
                      ? accent
                      : theme.colorScheme.onSurface.withValues(alpha: 0.92),
                ),
              ),
              const SizedBox(width: 5),
              AnimatedRotation(
                turns: _open ? 0.5 : 0.0,
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                child: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 19,
                  color: _open
                      ? accent
                      : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FerroDropdownRoute<T> extends PopupRoute<T> {
  _FerroDropdownRoute({
    required this.triggerRect,
    required this.options,
    required this.selectedValue,
    required this.minWidth,
    required this.maxWidth,
  });

  final Rect triggerRect;
  final List<FerroDropdownOption<T>> options;
  final T selectedValue;
  final double minWidth;
  final double maxWidth;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss menu';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 150);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: _FerroDropdownOverlay<T>(
        triggerRect: triggerRect,
        options: options,
        selectedValue: selectedValue,
        minWidth: minWidth,
        maxWidth: maxWidth,
        scaleAnimation: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
      ),
    );
  }
}

class _FerroDropdownOverlay<T> extends StatelessWidget {
  const _FerroDropdownOverlay({
    required this.triggerRect,
    required this.options,
    required this.selectedValue,
    required this.minWidth,
    required this.maxWidth,
    required this.scaleAnimation,
  });

  final Rect triggerRect;
  final List<FerroDropdownOption<T>> options;
  final T selectedValue;
  final double minWidth;
  final double maxWidth;
  final Animation<double> scaleAnimation;

  static const double _screenMargin = 10;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final mediaSize = MediaQuery.of(context).size;

    final menuWidth = triggerRect.width.clamp(minWidth, maxWidth);
    final estimatedHeight = 14.0 +
        options.fold<double>(
          0,
          (sum, opt) => sum + (opt.subtitle != null ? 54 : 42) + 2,
        );

    final spaceBelow = mediaSize.height - triggerRect.bottom - _screenMargin;
    final openUpward =
        spaceBelow < estimatedHeight && triggerRect.top > spaceBelow;

    final maxLeft = (mediaSize.width - menuWidth - _screenMargin)
        .clamp(_screenMargin, mediaSize.width);
    // Right-align with trigger when it sits near the right edge (e.g. Settings rows).
    final preferredLeft = triggerRect.right - menuWidth;
    final left = preferredLeft.clamp(_screenMargin, maxLeft).toDouble();

    final maxTop = (mediaSize.height - estimatedHeight - _screenMargin)
        .clamp(_screenMargin, mediaSize.height);
    final top = openUpward
        ? (triggerRect.top - estimatedHeight - 6)
            .clamp(_screenMargin, maxTop)
            .toDouble()
        : (triggerRect.bottom + 6).clamp(_screenMargin, maxTop).toDouble();

    final bg = isDark ? const Color(0xFF1A202B) : Colors.white;
    final borderColor =
        isDark ? const Color(0xFF2E384A) : const Color(0xFFD8E0EC);
    final accent = theme.colorScheme.primary;
    final hoverBg = isDark
        ? Colors.white.withValues(alpha: 0.065)
        : Colors.black.withValues(alpha: 0.045);

    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          Navigator.of(context).maybePop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => Navigator.of(context).maybePop(),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            width: menuWidth,
            child: ScaleTransition(
              alignment: openUpward
                  ? Alignment.bottomRight
                  : Alignment.topRight,
              scale: scaleAnimation,
              child: Material(
                color: bg,
                elevation: 16,
                shadowColor:
                    Colors.black.withValues(alpha: isDark ? 0.62 : 0.16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: borderColor, width: 1),
                ),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (mediaSize.height - _screenMargin * 2)
                        .clamp(120, 420),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final opt in options) ...[
                          _buildOptionTile(
                            context: context,
                            option: opt,
                            selected: opt.value == selectedValue,
                            accent: accent,
                            isDark: isDark,
                            hoverBg: hoverBg,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOptionTile({
    required BuildContext context,
    required FerroDropdownOption<T> option,
    required bool selected,
    required Color accent,
    required bool isDark,
    required Color hoverBg,
  }) {
    final theme = Theme.of(context);
    final selectedBg = accent.withValues(alpha: isDark ? 0.16 : 0.10);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: selected ? selectedBg : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          hoverColor: selected ? selectedBg : hoverBg,
          highlightColor: hoverBg,
          splashColor: accent.withValues(alpha: 0.12),
          onTap: () => Navigator.of(context).pop(option.value),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
            child: Row(
              children: [
                if (option.icon != null) ...[
                  Icon(
                    option.icon,
                    size: 18,
                    color: selected
                        ? accent
                        : theme.colorScheme.onSurface.withValues(alpha: 0.65),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        option.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 14.5,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? accent
                              : theme.colorScheme.onSurface,
                        ),
                      ),
                      if (option.subtitle != null) ...[
                        const SizedBox(height: 1),
                        Text(
                          option.subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 18,
                  child: selected
                      ? Icon(Icons.check_rounded, size: 18, color: accent)
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
