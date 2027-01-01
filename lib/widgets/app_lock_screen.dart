import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../services/screen_lock_service.dart';
import '../services/secure_prefs_service.dart';
import '../state/drive_controller.dart';
import 'ferrogram_logo.dart';

enum AppLockMode { unlock, setup }

/// Wraps the main workspace and gates it behind the local PIN lock on cold
/// start and when returning from the background after the configured timeout.
class AppLockGate extends StatefulWidget {
  const AppLockGate({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  final ScreenLockService _screenLock = ScreenLockService();
  bool _locked = false;
  bool _initialized = false;
  bool _checkingInitialDeviceLock = false;
  DateTime? _pausedAt;

  bool _usesDeviceScreenLock(DriveController controller) =>
      controller.appLockTimeoutSeconds ==
      SecurePrefsService.appLockUntilDeviceLock;

  void _lockNow(DriveController controller) {
    if (!controller.appLockEnabled || !controller.hasAppLockPin) return;
    _pausedAt = null;
    final wasCheckingInitialDeviceLock = _checkingInitialDeviceLock;
    _checkingInitialDeviceLock = false;
    controller.setMcpAccessUnlocked(false);
    if (mounted && (!_locked || wasCheckingInitialDeviceLock)) {
      setState(() {
        _locked = true;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _screenLock.attach(() {
      if (!mounted) return;
      final controller = context.read<DriveController>();
      if (_usesDeviceScreenLock(controller)) {
        _lockNow(controller);
        unawaited(_screenLock.clearPending());
      }
    });
  }

  @override
  void dispose() {
    _screenLock.detach();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      final controller = context.read<DriveController>();
      final shouldUseAppLock =
          controller.appLockEnabled && controller.hasAppLockPin;
      if (shouldUseAppLock && _usesDeviceScreenLock(controller)) {
        _checkingInitialDeviceLock = true;
        controller.setMcpAccessUnlocked(false);
        unawaited(_initializeDeviceScreenLock(controller));
      } else {
        _locked = shouldUseAppLock;
        controller.setMcpAccessUnlocked(!_locked);
      }
    }
  }

  Future<void> _initializeDeviceScreenLock(DriveController controller) async {
    final screenLocked = await _screenLock.consumeScreenLocked();
    if (!mounted || !_checkingInitialDeviceLock) return;
    final shouldLock =
        screenLocked &&
        controller.appLockEnabled &&
        controller.hasAppLockPin &&
        _usesDeviceScreenLock(controller);
    controller.setMcpAccessUnlocked(!shouldLock);
    setState(() {
      _locked = shouldLock;
      _checkingInitialDeviceLock = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = context.read<DriveController>();
    if (!controller.appLockEnabled || !controller.hasAppLockPin) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (!_usesDeviceScreenLock(controller)) {
        _pausedAt ??= DateTime.now();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_usesDeviceScreenLock(controller)) {
        _pausedAt = null;
        unawaited(_checkDeviceScreenLocked(controller));
        return;
      }
      if (_pausedAt != null) {
        final elapsed = DateTime.now().difference(_pausedAt!);
        _pausedAt = null;
        if (elapsed.inSeconds >= controller.appLockTimeoutSeconds) {
          _lockNow(controller);
        }
      }
    }
  }

  Future<void> _checkDeviceScreenLocked(DriveController controller) async {
    final locked = await _screenLock.consumeScreenLocked();
    if (!mounted || !locked || !_usesDeviceScreenLock(controller)) return;
    _lockNow(controller);
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    if (_checkingInitialDeviceLock) {
      controller.setMcpAccessUnlocked(false);
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final shouldShowLock =
        _locked && controller.appLockEnabled && controller.hasAppLockPin;
    controller.setMcpAccessUnlocked(!shouldShowLock);
    if (!shouldShowLock) {
      return widget.child;
    }
    return AppLockScreen(
      mode: AppLockMode.unlock,
      onUnlocked: () {
        unawaited(_screenLock.clearPending());
        controller.setMcpAccessUnlocked(true);
        setState(() => _locked = false);
      },
    );
  }
}

class AppLockScreen extends StatefulWidget {
  const AppLockScreen({
    super.key,
    required this.mode,
    this.onUnlocked,
    this.onPinSet,
  });

  final AppLockMode mode;
  final VoidCallback? onUnlocked;
  final Future<void> Function(String pin)? onPinSet;

  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen> {
  static const int _pinLength = 4;

  String _entered = '';
  String? _firstPin;
  String? _error;
  bool _verifying = false;
  int _failedAttempts = 0;
  int _cooldownSeconds = 0;
  Timer? _cooldownTimer;
  bool _biometricAvailable = false;
  bool _biometricChecked = false;
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    if (widget.mode == AppLockMode.unlock) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_checkAndPromptBiometrics());
      });
    }
  }

  Future<void> _checkAndPromptBiometrics() async {
    if (!mounted || _biometricChecked) return;
    _biometricChecked = true;
    final controller = context.read<DriveController>();
    if (!controller.biometricUnlockEnabled) return;
    final avail = await controller.isBiometricAvailable();
    if (!mounted) return;
    setState(() => _biometricAvailable = avail);
    if (avail) {
      await _tryBiometricUnlock();
    }
  }

  Future<void> _tryBiometricUnlock() async {
    if (_verifying || !mounted) return;
    setState(() => _verifying = true);
    try {
      final ok = await context.read<DriveController>().authenticateWithBiometrics(
            reason: 'Verify identity to unlock FerroGram',
          );
      if (mounted && ok) {
        _failedAttempts = 0;
        widget.onUnlocked?.call();
      }
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  String get _title {
    if (widget.mode == AppLockMode.unlock) return 'Enter PIN to unlock';
    return _firstPin == null ? 'Create a 4-digit PIN' : 'Confirm your PIN';
  }

  String get _subtitle {
    if (widget.mode == AppLockMode.unlock) {
      return 'FerroGram is locked to protect your drive and encryption keys.';
    }
    return _firstPin == null
        ? 'You will be asked for this PIN when opening FerroGram.'
        : 'Re-enter the same PIN to confirm.';
  }

  void _startCooldown(int seconds) {
    _cooldownTimer?.cancel();
    setState(() => _cooldownSeconds = seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownSeconds <= 1) {
        timer.cancel();
        setState(() {
          _cooldownSeconds = 0;
          _error = null;
        });
      } else {
        setState(() => _cooldownSeconds--);
      }
    });
  }

  Future<void> _onDigit(String digit) async {
    if (_verifying || _cooldownSeconds > 0 || _entered.length >= _pinLength) {
      return;
    }
    setState(() {
      _entered += digit;
      _error = null;
    });
    if (_entered.length == _pinLength) {
      await _submitPin();
    }
  }

  void _onBackspace() {
    if (_verifying || _entered.isEmpty) return;
    setState(() {
      _entered = _entered.substring(0, _entered.length - 1);
      _error = null;
    });
  }

  Future<void> _submitPin() async {
    final pin = _entered;
    if (widget.mode == AppLockMode.setup) {
      if (_firstPin == null) {
        setState(() {
          _firstPin = pin;
          _entered = '';
        });
        return;
      }
      if (_firstPin != pin) {
        setState(() {
          _firstPin = null;
          _entered = '';
          _error = 'PINs did not match. Try again.';
        });
        return;
      }
      setState(() => _verifying = true);
      try {
        await widget.onPinSet?.call(pin);
        if (mounted) Navigator.of(context).pop(true);
      } finally {
        if (mounted) setState(() => _verifying = false);
      }
      return;
    }

    setState(() => _verifying = true);
    try {
      final ok = await context.read<DriveController>().verifyAppLockPin(pin);
      if (!mounted) return;
      if (ok) {
        _failedAttempts = 0;
        widget.onUnlocked?.call();
      } else {
        _failedAttempts++;
        setState(() {
          _entered = '';
          _error = _failedAttempts >= 5
              ? 'Too many attempts. Wait before trying again.'
              : 'Incorrect PIN. Please try again.';
        });
        if (_failedAttempts >= 5) {
          _startCooldown(15);
        }
      }
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isSetup = widget.mode == AppLockMode.setup;

    return Scaffold(
      appBar: isSetup ? AppBar(title: const Text('App Lock PIN')) : null,
      body: KeyboardListener(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: (event) {
          if (event is! KeyDownEvent) return;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.backspace) {
            _onBackspace();
            return;
          }
          final char = event.character;
          if (char != null && char.length == 1 && RegExp(r'^[0-9]$').hasMatch(char)) {
            unawaited(_onDigit(char));
          }
        },
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const FerroGramLogo(size: 64, borderRadius: 16),
                    const SizedBox(height: 18),
                    Text(
                      _title,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _subtitle,
                      style: theme.textTheme.bodySmall,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 28),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < _pinLength; i++)
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 140),
                            margin: const EdgeInsets.symmetric(horizontal: 10),
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: i < _entered.length
                                  ? theme.colorScheme.primary
                                  : Colors.transparent,
                              border: Border.all(
                                color: i < _entered.length
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.onSurface
                                        .withValues(alpha: 0.35),
                                width: 2,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 22,
                      child: _verifying
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : (_cooldownSeconds > 0
                              ? Text(
                                  'Try again in ${_cooldownSeconds}s',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: Colors.redAccent,
                                    fontWeight: FontWeight.w600,
                                  ),
                                )
                              : (_error != null
                                  ? Text(
                                      _error!,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: Colors.redAccent,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    )
                                  : null)),
                    ),
                    const SizedBox(height: 22),
                    _buildKeypad(theme),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKeypad(ThemeData theme) {
    const rows = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
      ['', '0', 'back'],
    ];

    return Column(
      children: [
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final key in row)
                  if (key.isEmpty)
                    SizedBox(
                      width: 72,
                      height: 64,
                      child: (widget.mode == AppLockMode.unlock &&
                              _biometricAvailable)
                          ? IconButton(
                              tooltip: 'Unlock with biometrics',
                              onPressed: _tryBiometricUnlock,
                              icon: const Icon(
                                Icons.fingerprint_rounded,
                                size: 30,
                              ),
                            )
                          : null,
                    )
                  else if (key == 'back')
                    SizedBox(
                      width: 72,
                      height: 64,
                      child: IconButton(
                        tooltip: 'Backspace',
                        onPressed: _onBackspace,
                        icon: const Icon(Icons.backspace_outlined),
                      ),
                    )
                  else
                    SizedBox(
                      width: 72,
                      height: 64,
                      child: Material(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(18),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(18),
                          onTap: () => _onDigit(key),
                          child: Center(
                            child: Text(
                              key,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
              ],
            ),
          ),
      ],
    );
  }
}
