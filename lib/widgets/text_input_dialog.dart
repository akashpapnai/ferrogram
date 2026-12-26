import 'package:flutter/material.dart';

/// Displays a modal text-input dialog whose [TextEditingController] is owned by
/// a [StatefulWidget] so it is disposed strictly after the route's exit
/// animation completes (preventing "used after being disposed" assertions).
Future<String?> showFerroTextInputDialog({
  required BuildContext context,
  required String title,
  required String labelText,
  String initialValue = '',
  String? hintText,
  String? suffixText,
  int? maxLength,
  String confirmLabel = 'OK',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _FerroTextInputDialog(
      title: title,
      labelText: labelText,
      initialValue: initialValue,
      hintText: hintText,
      suffixText: suffixText,
      maxLength: maxLength,
      confirmLabel: confirmLabel,
    ),
  );
}

class _FerroTextInputDialog extends StatefulWidget {
  const _FerroTextInputDialog({
    required this.title,
    required this.labelText,
    required this.initialValue,
    this.hintText,
    this.suffixText,
    this.maxLength,
    required this.confirmLabel,
  });

  final String title;
  final String labelText;
  final String initialValue;
  final String? hintText;
  final String? suffixText;
  final int? maxLength;
  final String confirmLabel;

  @override
  State<_FerroTextInputDialog> createState() => _FerroTextInputDialogState();
}

class _FerroTextInputDialogState extends State<_FerroTextInputDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        maxLength: widget.maxLength,
        decoration: InputDecoration(
          labelText: widget.labelText,
          hintText: widget.hintText,
          suffixText: widget.suffixText,
        ),
        onSubmitted: (v) {
          if (ModalRoute.of(context)?.isCurrent == true) {
            Navigator.pop(context, v);
          }
        },
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context);
            }
          },
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context, _ctrl.text);
            }
          },
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
