import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/country_dial_code.dart';
import '../state/drive_controller.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const MethodChannel _appRetainChannel =
      MethodChannel('com.ferrogram.ferrogram/app_retain');

  final _formKey = GlobalKey<FormState>();
  final _phoneFormKey = GlobalKey<FormState>();
  final _apiIdCtrl = TextEditingController();
  final _apiHashCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  CountryDialCode _selectedCountry = CountryDialCode.detectDefault();
  bool _obscurePassword = true;

  @override
  void dispose() {
    _apiIdCtrl.dispose();
    _apiHashCtrl.dispose();
    _phoneCtrl.dispose();
    _codeCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<DriveController>();
    final theme = Theme.of(context);

    return PopScope(
      canPop: controller.authStep != AuthStep.phone && !Platform.isAndroid,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (controller.authStep == AuthStep.phone && !controller.busy) {
          controller.backToCredentials();
        } else if (Platform.isAndroid) {
          unawaited(
            _appRetainChannel
                .invokeMethod<void>('moveToBackground')
                .catchError((Object _) {}),
          );
        }
      },
      child: Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: Image.asset(
                          'assets/images/ferrogram_logo.png',
                          width: 56,
                          height: 56,
                          filterQuality: FilterQuality.high,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'FerroGram',
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.5,
                              ),
                            ),
                            Text(
                              'Your serverless Telegram cloud drive',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurface
                                    .withValues(alpha: 0.65),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  if (controller.error != null) ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.redAccent.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.error_outline_rounded,
                            color: Colors.redAccent,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              controller.error!,
                              style: const TextStyle(color: Colors.redAccent),
                            ),
                          ),
                          IconButton(
                            onPressed: controller.clearError,
                            icon: const Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: Colors.redAccent,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(22),
                      child: switch (controller.authStep) {
                        AuthStep.credentials => _buildCredentialsStep(controller),
                        AuthStep.phone => _buildPhoneStep(controller),
                        AuthStep.code => _buildCodeStep(controller),
                        AuthStep.password => _buildPasswordStep(controller),
                        AuthStep.channelSelect => _buildChannelStep(controller),
                        AuthStep.ready => const SizedBox.shrink(),
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
    );
  }

  Widget _buildCredentialsStep(DriveController controller) {
    final theme = Theme.of(context);
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                '1. API Credentials',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              TextButton.icon(
                onPressed: _showApiHelpDialog,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                ),
                icon: const Icon(Icons.help_outline_rounded, size: 20),
                label: const Text('Where do I get API ID & API Hash?'),
              ),
            ],
          ),
          const SizedBox(height: 18),
          TextFormField(
            controller: _apiIdCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'API ID',
              hintText: 'e.g. 12345678',
              prefixIcon: Icon(Icons.key_rounded),
            ),
            validator: (v) {
              if (v == null || int.tryParse(v.trim()) == null) {
                return 'Enter a valid numeric API ID';
              }
              return null;
            },
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _apiHashCtrl,
            decoration: const InputDecoration(
              labelText: 'API Hash',
              hintText: '32-character hex string',
              prefixIcon: Icon(Icons.vpn_key_outlined),
            ),
            validator: (v) {
              if (v == null || v.trim().length < 16) {
                return 'Enter your Telegram API Hash';
              }
              return null;
            },
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: controller.busy
                ? null
                : () {
                    if (!_formKey.currentState!.validate()) return;
                    controller.submitApiCredentials(
                      apiId: int.parse(_apiIdCtrl.text.trim()),
                      apiHash: _apiHashCtrl.text.trim(),
                    );
                  },
            icon: const Icon(Icons.arrow_forward_rounded),
            label: const Text('Continue'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showApiHelpDialog() {
    const portalUrl = 'https://my.telegram.org';
    final theme = Theme.of(context);

    Future<void> openPortal() async {
      final uri = Uri.parse(portalUrl);
      bool launched = false;
      Object? lastError;

      try {
        launched = await launchUrl(
          uri,
          mode: Platform.isLinux
              ? LaunchMode.platformDefault
              : LaunchMode.externalApplication,
        );
      } catch (e) {
        lastError = e;
      }

      if (!launched && Platform.isLinux) {
        try {
          final result = await Process.run('xdg-open', [portalUrl]);
          launched = result.exitCode == 0;
          if (!launched && lastError == null) {
            lastError = result.stderr;
          }
        } catch (e) {
          lastError = e;
        }
      }

      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lastError != null
                  ? 'Could not open browser ($lastError). Copy the link instead.'
                  : 'Could not open browser. Please visit $portalUrl',
            ),
          ),
        );
      }
    }

    Widget step(String number, String text) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.16),
                shape: BoxShape.circle,
              ),
              child: Text(
                number,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
          ],
        ),
      );
    }

    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('How to get API ID & API Hash'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              step('1', 'Open my.telegram.org in your browser and sign in with your Telegram phone number.'),
              step('2', 'Select "API development tools".'),
              step('3', 'Fill in an App title and Short name (for example, "FerroGram" and "ferrogram"), pick a platform, and create the app.'),
              step('4', 'Copy the shown "App api_id" and "App api_hash" and paste them into FerroGram.'),
              const SizedBox(height: 12),
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: openPortal,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: theme.colorScheme.outline),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          portalUrl,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.primary,
                            decoration: TextDecoration.underline,
                            decorationColor: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Open in browser',
                        icon: Icon(
                          Icons.open_in_new_rounded,
                          size: 22,
                          color: theme.colorScheme.primary,
                        ),
                        onPressed: openPortal,
                      ),
                      IconButton(
                        tooltip: 'Copy link',
                        icon: const Icon(Icons.copy_rounded, size: 22),
                        onPressed: () async {
                          await Clipboard.setData(
                            const ClipboardData(text: portalUrl),
                          );
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Copied https://my.telegram.org'),
                              ),
                            );
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Keep your API Hash private. FerroGram stores it only in your device keychain.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Got it'),
          ),
        ],
      ),
    );
  }

  String _buildFullPhoneNumber() {
    final raw = _phoneCtrl.text.trim();
    final parsed = CountryDialCode.tryParseInternational(raw);
    if (parsed != null) {
      return '+${parsed.country.dialCode}${parsed.nationalDigits}';
    }
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    return '+${_selectedCountry.dialCode}$digits';
  }

  void _onPhoneChanged(String value) {
    final parsed = CountryDialCode.tryParseInternational(value);
    if (parsed != null && parsed.nationalDigits.isNotEmpty) {
      setState(() {
        _selectedCountry = parsed.country;
        _phoneCtrl.value = TextEditingValue(
          text: parsed.nationalDigits,
          selection: TextSelection.collapsed(
            offset: parsed.nationalDigits.length,
          ),
        );
      });
    }
  }

  Future<void> _showCountryPicker() async {
    final picked = await showDialog<CountryDialCode>(
      context: context,
      builder: (ctx) => _CountryPickerDialog(selected: _selectedCountry),
    );
    if (picked != null && mounted) {
      setState(() => _selectedCountry = picked);
    }
  }

  void _submitPhoneLogin(DriveController controller) {
    if (controller.busy || !_phoneFormKey.currentState!.validate()) return;
    controller.startPhoneLogin(phoneNumber: _buildFullPhoneNumber());
  }

  Widget _buildPhoneStep(DriveController controller) {
    final theme = Theme.of(context);
    return Form(
      key: _phoneFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '2. Phone Number',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Select your country and enter the phone number associated with your Telegram account.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tooltip(
                message: 'Select country (${_selectedCountry.name})',
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 100,
                    maxWidth: 184,
                  ),
                  child: IntrinsicWidth(
                    child: InkWell(
                      onTap: controller.busy ? null : _showCountryPicker,
                      borderRadius: BorderRadius.circular(12),
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Country',
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 14,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _selectedCountry.flag,
                              style: const TextStyle(fontSize: 18),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                _selectedCountry.displayDialCode,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 2),
                            const Icon(Icons.arrow_drop_down_rounded, size: 22),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextFormField(
                  controller: _phoneCtrl,
                  keyboardType: TextInputType.phone,
                  autofocus: true,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9\s\-()+]')),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Phone Number',
                    hintText: '555 000 0000',
                    prefixIcon: Icon(Icons.phone_outlined),
                  ),
                  onChanged: _onPhoneChanged,
                  validator: (v) {
                    final digits = (v ?? '').replaceAll(RegExp(r'[^0-9]'), '');
                    final totalLength = _selectedCountry.dialCode.length + digits.length;
                    if (digits.length < 5 || totalLength > 15) {
                      return 'Enter a valid phone number';
                    }
                    return null;
                  },
                  onFieldSubmitted: (_) => _submitPhoneLogin(controller),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: controller.busy ? null : () => _submitPhoneLogin(controller),
            icon: controller.busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send_rounded),
            label: Text(controller.busy ? 'Connecting…' : 'Send login code'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: controller.busy ? null : controller.backToCredentials,
            child: const Text('Back'),
          ),
        ],
      ),
    );
  }

  Widget _buildCodeStep(DriveController controller) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '3. Enter login code',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'We sent a verification code to ${controller.session?.userPhone ?? 'your Telegram app'}.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
          ),
        ),
        const SizedBox(height: 18),
        TextField(
          controller: _codeCtrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Telegram Code',
            hintText: '12345',
            prefixIcon: Icon(Icons.sms_outlined),
          ),
          onSubmitted: (v) {
            if (!controller.busy && v.trim().isNotEmpty) {
              controller.submitLoginCode(v.trim());
            }
          },
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: controller.busy
              ? null
              : () => controller.submitLoginCode(_codeCtrl.text.trim()),
          icon: controller.busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check_rounded),
          label: Text(controller.busy ? 'Verifying…' : 'Verify code'),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: controller.busy ? null : controller.restartAuth,
          child: const Text('Start over'),
        ),
      ],
    );
  }

  Widget _buildPasswordStep(DriveController controller) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '2FA Cloud Password',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          controller.twoFactorHint != null &&
                  controller.twoFactorHint!.isNotEmpty
              ? 'Hint: ${controller.twoFactorHint}'
              : 'Enter your Telegram two-step verification password.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
          ),
        ),
        const SizedBox(height: 18),
        TextField(
          controller: _passwordCtrl,
          obscureText: _obscurePassword,
          autofocus: true,
          decoration: InputDecoration(
            labelText: 'Cloud Password',
            prefixIcon: const Icon(Icons.lock_outline_rounded),
            suffixIcon: IconButton(
              onPressed: () =>
                  setState(() => _obscurePassword = !_obscurePassword),
              icon: Icon(
                _obscurePassword
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
            ),
          ),
          onSubmitted: (v) {
            if (!controller.busy && v.isNotEmpty) {
              controller.submitTwoFactorPassword(v);
            }
          },
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: controller.busy
              ? null
              : () => controller.submitTwoFactorPassword(_passwordCtrl.text),
          icon: controller.busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.lock_open_rounded),
          label: Text(controller.busy ? 'Signing in…' : 'Sign in'),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
      ],
    );
  }

  Widget _buildChannelStep(DriveController controller) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Setting up FerroGramDrive',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 10),
        Text(
          controller.error != null
              ? 'Could not prepare your private "FerroGramDrive" channel.'
              : 'Connecting to your private "FerroGramDrive" channel…',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 22),
        if (controller.error != null)
          FilledButton.icon(
            onPressed: controller.busy
                ? null
                : controller.retryDefaultChannelSetup,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Retry'),
          )
        else
          const Center(child: CircularProgressIndicator()),
      ],
    );
  }
}

class _CountryPickerDialog extends StatefulWidget {
  const _CountryPickerDialog({required this.selected});

  final CountryDialCode selected;

  @override
  State<_CountryPickerDialog> createState() => _CountryPickerDialogState();
}

class _CountryPickerDialogState extends State<_CountryPickerDialog> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final normalized = _query.trim().toLowerCase();
    final filtered = normalized.isEmpty
        ? CountryDialCode.all
        : CountryDialCode.all.where((c) {
            return c.name.toLowerCase().contains(normalized) ||
                c.isoCode.toLowerCase().contains(normalized) ||
                c.dialCode.contains(normalized.replaceFirst('+', ''));
          }).toList();

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 540),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Select country',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: 'Search country or code (e.g. India, +91)',
                  prefixIcon: const Icon(Icons.search_rounded),
                  isDense: true,
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear_rounded, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Text(
                          'No matching countries',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.6),
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (ctx, i) {
                          final country = filtered[i];
                          final isSelected =
                              country.isoCode == widget.selected.isoCode;
                          return ListTile(
                            dense: true,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            selected: isSelected,
                            leading: Text(
                              country.flag,
                              style: const TextStyle(fontSize: 22),
                            ),
                            title: Text(country.name),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  country.displayDialCode,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: isSelected
                                        ? theme.colorScheme.primary
                                        : theme.colorScheme.onSurface
                                            .withValues(alpha: 0.7),
                                  ),
                                ),
                                if (isSelected) ...[
                                  const SizedBox(width: 6),
                                  Icon(
                                    Icons.check_rounded,
                                    size: 18,
                                    color: theme.colorScheme.primary,
                                  ),
                                ],
                              ],
                            ),
                            onTap: () => Navigator.pop(context, country),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
