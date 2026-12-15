import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/config.dart';
import '../../theme/app_theme.dart';
import 'auth_controller.dart';

String? validateEmail(String? v) {
  final s = v?.trim() ?? '';
  if (s.isEmpty) return 'Enter your email address';
  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s)) return 'Enter a valid email address';
  return null;
}

String? validatePassword(String? v) => (v == null || v.isEmpty) ? 'Enter your password' : null;

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});
  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(authControllerProvider.notifier).login(_email.text, _password.text);
      TextInput.finishAutofillContext();
    } catch (e) {
      final err = ApiException.from(e);
      setState(() => _error = switch (err.code) {
            'invalid_credentials' => 'Incorrect email or password.',
            'account_disabled' => 'This account has been disabled. Contact your administrator.',
            'rate_limited' => 'Too many attempts. Wait a minute and try again.',
            _ => err.isNetwork ? 'Cannot reach the monitoring server. Check your connection and try again.' : err.message,
          });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final auth = ref.watch(authControllerProvider);
    final sessionMessage = auth is AuthSignedOut ? auth.message : null;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Space.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: AutofillGroup(
                child: Form(
                  key: _form,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: 56,
                        height: 56,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: t.colorScheme.primaryContainer, borderRadius: BorderRadius.circular(Radii.card)),
                        child: Icon(Icons.cell_tower_rounded, color: t.colorScheme.onPrimaryContainer, size: 30),
                      ),
                    ),
                    const SizedBox(height: Space.lg),
                    Text('Pole Monitor', style: t.textTheme.headlineSmall),
                    const SizedBox(height: Space.xs),
                    Text('Sign in to see pole and fan status in your area.',
                        style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                    const SizedBox(height: Space.xl),
                    if (sessionMessage != null && _error == null) _Notice(text: sessionMessage, icon: Icons.info_outline_rounded),
                    if (_error != null) _Notice(text: _error!, icon: Icons.error_outline_rounded, error: true),
                    TextFormField(
                      controller: _email,
                      enabled: !_busy,
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.username, AutofillHints.email],
                      textInputAction: TextInputAction.next,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'Email', prefixIcon: Icon(Icons.alternate_email_rounded)),
                      validator: validateEmail,
                    ),
                    const SizedBox(height: Space.md),
                    TextFormField(
                      controller: _password,
                      enabled: !_busy,
                      obscureText: _obscure,
                      autofillHints: const [AutofillHints.password],
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: 'Password',
                        prefixIcon: const Icon(Icons.lock_outline_rounded),
                        suffixIcon: IconButton(
                          tooltip: _obscure ? 'Show password' : 'Hide password',
                          icon: Icon(_obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                      validator: validatePassword,
                    ),
                    const SizedBox(height: Space.xl),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.4))
                          : const Text('Sign in'),
                    ),
                    const SizedBox(height: Space.xl),
                    Text(
                      'Server: ${Uri.tryParse(AppConfig.apiBaseUrl)?.host ?? AppConfig.apiBaseUrl}',
                      textAlign: TextAlign.center,
                      style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.outline),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, required this.icon, this.error = false});
  final String text;
  final IconData icon;
  final bool error;
  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.only(bottom: Space.lg),
        padding: const EdgeInsets.all(Space.md),
        decoration: BoxDecoration(
          color: error ? s.errorContainer : s.secondaryContainer,
          borderRadius: BorderRadius.circular(Radii.tile),
        ),
        child: Row(children: [
          Icon(icon, color: error ? s.onErrorContainer : s.onSecondaryContainer, size: 20),
          const SizedBox(width: Space.sm),
          Expanded(child: Text(text, style: TextStyle(color: error ? s.onErrorContainer : s.onSecondaryContainer))),
        ]),
      ),
    );
  }
}
