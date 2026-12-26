import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class FerroMenuEntry<T> {
  const FerroMenuEntry({
    required this.value,
    required this.icon,
    required this.label,
    this.iconColor,
    this.destructive = false,
    this.dividerBefore = false,
    this.children,
  });

  final T value;
  final IconData icon;
  final String label;
  final Color? iconColor;
  final bool destructive;
  final bool dividerBefore;
  final List<FerroMenuEntry<T>>? children;

  bool get hasChildren => children != null && children!.isNotEmpty;
}

/// Shows a sleek, compact context menu anchored at [globalPosition]
/// with consistent styling across right-click and overflow-button triggers.
/// Supports nested submenus via [FerroMenuEntry.children].
Future<T?> showFerroContextMenu<T>({
  required BuildContext context,
  required Offset globalPosition,
  required List<FerroMenuEntry<T>> entries,
  String? header,
  IconData? headerIcon,
  Color? headerIconColor,
}) {
  final hasSubmenu = entries.any((e) => e.hasChildren);
  if (hasSubmenu) {
    return Navigator.of(context, rootNavigator: false).push<T>(
      _FerroCascadingMenuRoute<T>(
        globalPosition: globalPosition,
        entries: entries,
        header: header,
        headerIcon: headerIcon,
        headerIconColor: headerIconColor,
      ),
    );
  }

  final overlayObj = Overlay.of(context).context.findRenderObject();
  if (overlayObj is! RenderBox || !overlayObj.hasSize) {
    return Future.value(null);
  }
  final overlay = overlayObj;
  final theme = Theme.of(context);
  final isDark = theme.brightness == Brightness.dark;

  final bg = isDark ? const Color(0xFF1D232C) : Colors.white;
  final borderColor =
      isDark ? const Color(0xFF303846) : const Color(0xFFDDE2E9);
  final hoverColor = isDark
      ? Colors.white.withValues(alpha: 0.07)
      : Colors.black.withValues(alpha: 0.05);
  final dangerColor = const Color(0xFFF85149);
  final dangerHover = dangerColor.withValues(alpha: 0.12);
  final textColor = theme.colorScheme.onSurface;
  final mutedIcon = theme.colorScheme.onSurface.withValues(alpha: 0.72);

  final items = <PopupMenuEntry<T>>[];

  if (header != null && header.isNotEmpty) {
    items.add(
      PopupMenuItem<T>(
        enabled: false,
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          children: [
            if (headerIcon != null) ...[
              Icon(
                headerIcon,
                size: 18,
                color: headerIconColor ?? mutedIcon,
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                header,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    items.add(
      const PopupMenuDivider(
        height: 10,
      ),
    );
  }

  for (final entry in entries) {
    if (entry.dividerBefore) {
      items.add(const PopupMenuDivider(height: 10));
    }
    final fg = entry.destructive ? dangerColor : textColor;
    final ic = entry.destructive ? dangerColor : (entry.iconColor ?? mutedIcon);
    items.add(
      _FerroPopupMenuItem<T>(
        value: entry.value,
        height: 40,
        hoverColor: entry.destructive ? dangerHover : hoverColor,
        child: Row(
          children: [
            Icon(entry.icon, size: 20, color: ic),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                entry.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  return showMenu<T>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
      Offset.zero & overlay.size,
    ),
    constraints: const BoxConstraints(minWidth: 224, maxWidth: 280),
    color: bg,
    surfaceTintColor: Colors.transparent,
    elevation: 14,
    shadowColor: Colors.black.withValues(alpha: isDark ? 0.6 : 0.18),
    menuPadding: const EdgeInsets.symmetric(vertical: 6),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: borderColor, width: 1),
    ),
    items: items,
  );
}

class _FerroCascadingMenuRoute<T> extends PopupRoute<T> {
  _FerroCascadingMenuRoute({
    required this.globalPosition,
    required this.entries,
    this.header,
    this.headerIcon,
    this.headerIconColor,
  });

  final Offset globalPosition;
  final List<FerroMenuEntry<T>> entries;
  final String? header;
  final IconData? headerIcon;
  final Color? headerIconColor;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss menu';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return FadeTransition(
      opacity: animation,
      child: _FerroCascadingMenuOverlay<T>(
        globalPosition: globalPosition,
        entries: entries,
        header: header,
        headerIcon: headerIcon,
        headerIconColor: headerIconColor,
      ),
    );
  }
}

class _FerroCascadingMenuOverlay<T> extends StatefulWidget {
  const _FerroCascadingMenuOverlay({
    required this.globalPosition,
    required this.entries,
    this.header,
    this.headerIcon,
    this.headerIconColor,
  });

  final Offset globalPosition;
  final List<FerroMenuEntry<T>> entries;
  final String? header;
  final IconData? headerIcon;
  final Color? headerIconColor;

  @override
  State<_FerroCascadingMenuOverlay<T>> createState() =>
      _FerroCascadingMenuOverlayState<T>();
}

class _FerroCascadingMenuOverlayState<T>
    extends State<_FerroCascadingMenuOverlay<T>> {
  static const double _menuWidth = 236;
  static const double _submenuWidth = 224;
  static const double _itemHeight = 40;
  static const double _dividerHeight = 10;
  static const double _headerHeight = 48;
  static const double _verticalPadding = 6;
  static const double _screenMargin = 8;

  int? _openSubmenuIndex;
  double _submenuTop = 0;
  Timer? _closeTimer;

  double _estimatedMenuHeight(
    List<FerroMenuEntry<T>> entries, {
    bool hasHeader = false,
  }) {
    var height = _verticalPadding * 2;
    if (hasHeader) height += _headerHeight;
    for (final e in entries) {
      if (e.dividerBefore) height += _dividerHeight;
      height += _itemHeight + 2;
    }
    return height;
  }

  double _offsetYForEntry(int index) {
    var y = _verticalPadding;
    if (widget.header != null && widget.header!.isNotEmpty) {
      y += _headerHeight;
    }
    for (var i = 0; i < index; i++) {
      if (widget.entries[i].dividerBefore) y += _dividerHeight;
      y += _itemHeight + 2;
    }
    if (widget.entries[index].dividerBefore) y += _dividerHeight;
    return y;
  }

  void _openSubmenu(int index, double rowTop) {
    _closeTimer?.cancel();
    if (_openSubmenuIndex == index && _submenuTop == rowTop) return;
    setState(() {
      _openSubmenuIndex = index;
      _submenuTop = rowTop;
    });
  }

  void _scheduleCloseSubmenu() {
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 140), () {
      if (mounted && _openSubmenuIndex != null) {
        setState(() => _openSubmenuIndex = null);
      }
    });
  }

  void _cancelCloseSubmenu() {
    _closeTimer?.cancel();
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mediaSize = MediaQuery.of(context).size;
    final hasHeader = widget.header != null && widget.header!.isNotEmpty;
    final mainHeight = _estimatedMenuHeight(
      widget.entries,
      hasHeader: hasHeader,
    );

    final maxLeft =
        (mediaSize.width - _menuWidth - _screenMargin).clamp(
          _screenMargin,
          mediaSize.width < _screenMargin ? _screenMargin : mediaSize.width,
        );
    final maxTop =
        (mediaSize.height - mainHeight - _screenMargin).clamp(
          _screenMargin,
          mediaSize.height < _screenMargin ? _screenMargin : mediaSize.height,
        );
    final mainLeft = widget.globalPosition.dx
        .clamp(_screenMargin, maxLeft)
        .toDouble();
    final mainTop = widget.globalPosition.dy
        .clamp(_screenMargin, maxTop)
        .toDouble();

    final openIdx = _openSubmenuIndex;
    final activeEntry =
        (openIdx != null && openIdx >= 0 && openIdx < widget.entries.length)
            ? widget.entries[openIdx]
            : null;

    double? subLeft;
    double? subTop;
    if (activeEntry != null && activeEntry.hasChildren) {
      final subHeight = _estimatedMenuHeight(activeEntry.children!);
      final fitsRight =
          mainLeft + _menuWidth + _submenuWidth + 4 + _screenMargin <=
              mediaSize.width;
      final safeWidthMax =
          mediaSize.width < _screenMargin ? _screenMargin : mediaSize.width;
      final safeHeightMax =
          mediaSize.height < _screenMargin ? _screenMargin : mediaSize.height;
      subLeft = fitsRight
          ? mainLeft + _menuWidth
          : (mainLeft - _submenuWidth - 4).clamp(_screenMargin, safeWidthMax);
      subTop = (mainTop + _submenuTop - _verticalPadding)
          .clamp(
            _screenMargin,
            (mediaSize.height - subHeight - _screenMargin)
                .clamp(_screenMargin, safeHeightMax),
          )
          .toDouble();
    }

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
              onSecondaryTap: () => Navigator.of(context).maybePop(),
            ),
          ),
          Positioned(
            left: mainLeft,
            top: mainTop,
            width: _menuWidth,
            child: _buildMenuCard(
              context: context,
              entries: widget.entries,
              header: widget.header,
              headerIcon: widget.headerIcon,
              headerIconColor: widget.headerIconColor,
              isSubmenu: false,
            ),
          ),
          if (activeEntry != null &&
              activeEntry.hasChildren &&
              subLeft != null &&
              subTop != null)
            Positioned(
              left: subLeft,
              top: subTop,
              width: _submenuWidth + 4,
              child: MouseRegion(
                onEnter: (_) => _cancelCloseSubmenu(),
                onExit: (_) => _scheduleCloseSubmenu(),
                child: Padding(
                  padding: EdgeInsets.only(
                    left: subLeft >= mainLeft ? 4 : 0,
                    right: subLeft < mainLeft ? 4 : 0,
                  ),
                  child: _buildMenuCard(
                    context: context,
                    entries: activeEntry.children!,
                    isSubmenu: true,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMenuCard({
    required BuildContext context,
    required List<FerroMenuEntry<T>> entries,
    String? header,
    IconData? headerIcon,
    Color? headerIconColor,
    required bool isSubmenu,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF1D232C) : Colors.white;
    final borderColor =
        isDark ? const Color(0xFF303846) : const Color(0xFFDDE2E9);
    final hoverColor = isDark
        ? Colors.white.withValues(alpha: 0.07)
        : Colors.black.withValues(alpha: 0.05);
    const dangerColor = Color(0xFFF85149);
    final dangerHover = dangerColor.withValues(alpha: 0.12);
    final textColor = theme.colorScheme.onSurface;
    final mutedIcon = theme.colorScheme.onSurface.withValues(alpha: 0.72);

    return Material(
      color: bg,
      elevation: 14,
      shadowColor: Colors.black.withValues(alpha: isDark ? 0.6 : 0.18),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: borderColor, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: (MediaQuery.of(context).size.height - _screenMargin * 2)
              .clamp(80.0, 2000.0),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: _verticalPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            if (header != null && header.isNotEmpty) ...[
              Container(
                height: 38,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.centerLeft,
                child: Row(
                  children: [
                    if (headerIcon != null) ...[
                      Icon(
                        headerIcon,
                        size: 18,
                        color: headerIconColor ?? mutedIcon,
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: Text(
                        header,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.65),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: _dividerHeight),
            ],
            for (var i = 0; i < entries.length; i++) ...[
              if (entries[i].dividerBefore)
                const Divider(height: _dividerHeight),
              _buildEntryRow(
                entry: entries[i],
                index: i,
                isSubmenu: isSubmenu,
                hoverColor:
                    entries[i].destructive ? dangerHover : hoverColor,
                textColor: entries[i].destructive ? dangerColor : textColor,
                iconColor: entries[i].destructive
                    ? dangerColor
                    : (entries[i].iconColor ?? mutedIcon),
                isHighlighted: !isSubmenu && _openSubmenuIndex == i,
              ),
            ],
          ],
        ),
        ),
      ),
    );
  }

  Widget _buildEntryRow({
    required FerroMenuEntry<T> entry,
    required int index,
    required bool isSubmenu,
    required Color hoverColor,
    required Color textColor,
    required Color iconColor,
    required bool isHighlighted,
  }) {
    final rowTop = isSubmenu ? 0.0 : _offsetYForEntry(index);
    return MouseRegion(
      onEnter: (_) {
        if (!isSubmenu) {
          if (entry.hasChildren) {
            _openSubmenu(index, rowTop);
          } else {
            _scheduleCloseSubmenu();
          }
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        child: Material(
          color: isHighlighted ? hoverColor : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          child: InkWell(
            borderRadius: BorderRadius.circular(9),
            hoverColor: hoverColor,
            highlightColor: hoverColor,
            splashColor: hoverColor,
            onTap: () {
              if (entry.hasChildren && !isSubmenu) {
                _openSubmenu(index, rowTop);
              } else if (ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).pop(entry.value);
              }
            },
            child: Container(
              height: _itemHeight,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.centerLeft,
              child: Row(
                children: [
                  Icon(entry.icon, size: 20, color: iconColor),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      entry.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: textColor,
                      ),
                    ),
                  ),
                  if (entry.hasChildren) ...[
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 19,
                      color: textColor.withValues(alpha: 0.6),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FerroPopupMenuItem<T> extends PopupMenuItem<T> {
  const _FerroPopupMenuItem({
    required T super.value,
    required super.child,
    required this.hoverColor,
    super.height = 40,
  }) : super(padding: EdgeInsets.zero);

  final Color hoverColor;

  @override
  PopupMenuItemState<T, PopupMenuItem<T>> createState() =>
      _FerroPopupMenuItemState<T>();
}

class _FerroPopupMenuItemState<T>
    extends PopupMenuItemState<T, _FerroPopupMenuItem<T>> {
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        hoverColor: widget.hoverColor,
        highlightColor: widget.hoverColor,
        splashColor: widget.hoverColor,
        onTap: handleTap,
        child: Container(
          height: widget.height,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.centerLeft,
          child: widget.child,
        ),
      ),
    );
  }
}
