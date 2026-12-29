import 'package:flutter/material.dart';

/// Prompts for creating or unlocking a per-folder locked vault.
class VaultPassphraseDialog extends StatefulWidget {
  const VaultPassphraseDialog({
    super.key,
    required this.folderName,
    required this.isSetup,
    this.onVerify,
    this.onBiometricUnlock,
  });

  final String folderName;
  final bool isSetup;
  final Future<bool> Function(String passphrase)? onVerify;
  final Future<bool> Function()? onBiometricUnlock;

  @override
  State<VaultPassphraseDialog> createState() => _VaultPassphraseDialogState();
}

class _VaultPassphraseDialogState extends State<VaultPassphraseDialog> {
  final _passCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _passCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pass = _passCtrl.text;
    if (pass.length < 4) {
      setState(() => _error = 'Enter at least 4 characters.');
      return;
    }
    if (widget.isSetup) {
      if (pass != _confirmCtrl.text) {
        setState(() => _error = 'Passphrases do not match.');
        return;
      }
      Navigator.of(context).pop(pass);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await (widget.onVerify?.call(pass) ?? Future.value(true));
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop(pass);
      } else {
        setState(() => _error = 'Incorrect vault passphrase.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            widget.isSetup ? Icons.enhanced_encryption_outlined : Icons.lock_outline_rounded,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              widget.isSetup
                  ? 'Lock "${widget.folderName}" as Vault'
                  : 'Unlock "${widget.folderName}"',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.isSetup
                ? 'Files uploaded into this folder will always be encrypted with AES-256-GCM and protected by this passphrase.'
                : 'Enter the vault passphrase to open this encrypted folder.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passCtrl,
            obscureText: _obscure,
            autofocus: true,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'Vault passphrase',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          if (widget.isSetup) ...[
            const SizedBox(height: 10),
            TextField(
              controller: _confirmCtrl,
              obscureText: _obscure,
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                labelText: 'Confirm passphrase',
                border: OutlineInputBorder(),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        if (!widget.isSetup && widget.onBiometricUnlock != null)
          IconButton(
            tooltip: 'Unlock with biometrics',
            icon: const Icon(Icons.fingerprint_rounded),
            onPressed: _busy
                ? null
                : () async {
                    final ok = await widget.onBiometricUnlock!();
                    if (!context.mounted) return;
                    if (ok) {
                      Navigator.of(context).pop('__biometric__');
                    }
                  },
          ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(widget.isSetup ? 'Lock folder' : 'Unlock'),
        ),
      ],
    );
  }
}
