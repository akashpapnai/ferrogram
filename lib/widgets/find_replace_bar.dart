import 'package:flutter/material.dart';

/// Compact reusable Find & Replace bar shared across the Office suite editors
/// (Markdown, DOCX, XLSX) and document previews.
class FindReplaceBar extends StatelessWidget {
  const FindReplaceBar({
    super.key,
    required this.findController,
    this.replaceController,
    required this.matchCount,
    required this.currentMatchIndex,
    required this.caseSensitive,
    required this.onQueryChanged,
    required this.onToggleCaseSensitive,
    required this.onPrevious,
    required this.onNext,
    required this.onClose,
    this.onReplace,
    this.onReplaceAll,
    this.showReplace = true,
  });

  final TextEditingController findController;
  final TextEditingController? replaceController;
  final int matchCount;
  final int currentMatchIndex;
  final bool caseSensitive;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onToggleCaseSensitive;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onClose;
  final VoidCallback? onReplace;
  final VoidCallback? onReplaceAll;
  final bool showReplace;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = findController.text.isEmpty
        ? ''
        : (matchCount == 0 ? '0 / 0' : '${currentMatchIndex + 1} / $matchCount');

    return Material(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 210,
              child: TextField(
                controller: findController,
                autofocus: true,
                textInputAction: TextInputAction.search,
                onChanged: onQueryChanged,
                onSubmitted: (_) => onNext(),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Find…',
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  suffixText: label.isEmpty ? null : label,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Case sensitive',
              visualDensity: VisualDensity.compact,
              onPressed: onToggleCaseSensitive,
              icon: Text(
                'Aa',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: caseSensitive
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Previous match',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 20),
              onPressed: matchCount > 0 ? onPrevious : null,
            ),
            IconButton(
              tooltip: 'Next match',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
              onPressed: matchCount > 0 ? onNext : null,
            ),
            if (showReplace && replaceController != null) ...[
              SizedBox(
                width: 190,
                child: TextField(
                  controller: replaceController,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Replace with…',
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              TextButton(
                onPressed: matchCount > 0 ? onReplace : null,
                child: const Text('Replace'),
              ),
              TextButton(
                onPressed: matchCount > 0 ? onReplaceAll : null,
                child: const Text('Replace all'),
              ),
            ],
            IconButton(
              tooltip: 'Close find',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}
