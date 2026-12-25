import 'package:flutter/material.dart';

class FerroMenuEntry<T> {
  const FerroMenuEntry({
    required this.value,
    required this.icon,
    required this.label,
    this.destructive = false,
    this.dividerBefore = false,
  });

  final T value;
  final IconData icon;
  final String label;
  final bool destructive;
  final bool dividerBefore;
}

/// Shows a sleek, compact context menu anchored at [globalPosition]
/// with consistent styling across right-click and overflow-button triggers.
Future<T?> showFerroContextMenu<T>({
  required BuildContext context,
  required Offset globalPosition,
  required List<FerroMenuEntry<T>> entries,
  String? header,
  IconData? headerIcon,
  Color? headerIconColor,
}) {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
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
      PopupMenuDivider(
        height: 10,
      ),
    );
  }

  for (final entry in entries) {
    if (entry.dividerBefore) {
      items.add(const PopupMenuDivider(height: 10));
    }
    final fg = entry.destructive ? dangerColor : textColor;
    final ic = entry.destructive ? dangerColor : mutedIcon;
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
