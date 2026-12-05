import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/views/connect_server.dart';
import 'package:tempo/src/widgets/tempo_style.dart';

enum _Mode { signIn, setup, register }

/// Signs in to the connected server, and offers the two other ways in:
/// creating the first admin with the setup code the server prints at startup,
/// and joining with an invite code.
///
/// One screen with three forms rather than three pushed pages, so a finished
/// sign in has nothing to unwind: the server gate swaps this view for the app
/// as soon as the session exists. Every failure is shown as the server worded
/// it.
class LoginView extends ConsumerStatefulWidget {
  const LoginView({super.key, this.notice});

  /// Why the person is here when it was not their doing, such as an expired
  /// session.
  final String? notice;

  @override
  ConsumerState<LoginView> createState() => _LoginViewState();
}

class _LoginViewState extends ConsumerState<LoginView> {
  final _code = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  _Mode _mode = _Mode.signIn;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _username.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _switchTo(_Mode mode) {
    setState(() {
      _mode = mode;
      _error = null;
      // A password typed into one form is not carried into another.
      _code.clear();
      _password.clear();
      _confirm.clear();
    });
  }

  String? _problem(String username, String password) {
    if (_mode == _Mode.setup && _code.text.trim().isEmpty) {
      return 'Enter the setup code from the server log.';
    }
    if (_mode == _Mode.register && _code.text.trim().isEmpty) {
      return 'Enter your invite code.';
    }
    if (username.isEmpty || password.isEmpty) {
      return 'Enter a username and a password.';
    }
    if (_mode != _Mode.signIn && password != _confirm.text) {
      return 'The passwords do not match.';
    }
    return null;
  }

  Future<void> _submit() async {
    if (_busy) return;
    final username = _username.text.trim();
    final password = _password.text;
    final problem = _problem(username, password);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = ref.read(authRepositoryProvider);
    final Session session;
    try {
      session = await switch (_mode) {
        _Mode.signIn => repo.login(username, password),
        _Mode.setup => repo.setup(
          code: _code.text,
          username: username,
          password: password,
        ),
        _Mode.register => repo.register(
          inviteCode: _code.text,
          username: username,
          password: password,
        ),
      };
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = describeError(e);
        });
      }
      return;
    }
    // A session for a server the person has since left is not theirs to use.
    if (!mounted) return;
    await ref.read(authProvider.notifier).signIn(session);
  }

  void _changeServer(Uri server) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ConnectServerView(initialUrl: server),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final server = ref.watch(serverUrlProvider);
    final notice = widget.notice;
    final error = _error;
    final signIn = _mode == _Mode.signIn;

    final (title, action) = switch (_mode) {
      _Mode.signIn => ('Sign in', 'Sign in'),
      _Mode.setup => ('Set up this server', 'Create admin account'),
      _Mode.register => ('Join with an invite', 'Create account'),
    };

    return Scaffold(
      backgroundColor: TempoStyle.background,
      body: SafeArea(
        child: AutofillGroup(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
            children: [
              Text(title, style: TempoStyle.title),
              const SizedBox(height: 8),
              if (server != null)
                Row(
                  children: [
                    Icon(Icons.dns_outlined, size: 16, color: TempoStyle.muted),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        server.toString(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TempoStyle.body,
                      ),
                    ),
                    TextButton(
                      key: const Key('change-server'),
                      onPressed: _busy ? null : () => _changeServer(server),
                      style: TextButton.styleFrom(
                        foregroundColor: TempoStyle.muted,
                      ),
                      child: const Text('Change server'),
                    ),
                  ],
                ),
              if (_mode == _Mode.setup) ...[
                const SizedBox(height: 8),
                Text(
                  'This server has no accounts yet. Enter the one-time setup '
                  'code from its log, then choose the admin account.',
                  style: TempoStyle.body,
                ),
              ],
              if (notice != null) ...[
                const SizedBox(height: 16),
                Text(
                  notice,
                  key: const Key('login-notice'),
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
              ],
              const SizedBox(height: 24),
              if (!signIn) ...[
                _field(
                  key: _mode == _Mode.setup ? 'setup-code' : 'invite-code',
                  controller: _code,
                  hint: _mode == _Mode.setup ? 'Setup code' : 'Invite code',
                  icon: Icons.key_outlined,
                  capitalization: TextCapitalization.characters,
                ),
                const SizedBox(height: 12),
              ],
              _field(
                key: 'login-username',
                controller: _username,
                hint: 'Username',
                icon: Icons.person_outline,
                autofill: const [AutofillHints.username],
              ),
              const SizedBox(height: 12),
              _field(
                key: 'login-password',
                controller: _password,
                hint: 'Password',
                icon: Icons.lock_outline,
                obscure: true,
                autofill: [
                  signIn ? AutofillHints.password : AutofillHints.newPassword,
                ],
                last: signIn,
                onSubmitted: signIn ? (_) => _submit() : null,
              ),
              if (!signIn) ...[
                const SizedBox(height: 12),
                _field(
                  key: 'login-confirm',
                  controller: _confirm,
                  hint: 'Confirm password',
                  icon: Icons.lock_outline,
                  obscure: true,
                  autofill: const [AutofillHints.newPassword],
                  last: true,
                  onSubmitted: (_) => _submit(),
                ),
              ],
              if (error != null) ...[
                const SizedBox(height: 12),
                Text(error, style: TempoStyle.errorText),
              ],
              const SizedBox(height: 24),
              FilledButton(
                key: const Key('sign-in-submit'),
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(action),
              ),
              const SizedBox(height: 8),
              if (signIn) ...[
                _link(
                  key: 'go-setup',
                  label: 'First time on this server? Set it up',
                  onPressed: () => _switchTo(_Mode.setup),
                ),
                _link(
                  key: 'go-register',
                  label: 'Have an invite code? Join here',
                  onPressed: () => _switchTo(_Mode.register),
                ),
              ] else
                _link(
                  key: 'go-sign-in',
                  label: 'Back to sign in',
                  onPressed: () => _switchTo(_Mode.signIn),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _link({
    required String key,
    required String label,
    required VoidCallback onPressed,
  }) => TextButton(
    key: Key(key),
    onPressed: _busy ? null : onPressed,
    style: TextButton.styleFrom(foregroundColor: TempoStyle.muted),
    child: Text(label),
  );

  Widget _field({
    required String key,
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool obscure = false,
    bool last = false,
    Iterable<String>? autofill,
    TextCapitalization capitalization = TextCapitalization.none,
    ValueChanged<String>? onSubmitted,
  }) {
    return TextField(
      key: Key(key),
      controller: controller,
      enabled: !_busy,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      textCapitalization: capitalization,
      autofillHints: autofill,
      keyboardType: obscure ? TextInputType.visiblePassword : null,
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      onSubmitted: onSubmitted,
      style: const TextStyle(color: Colors.white, fontSize: 16),
      decoration: TempoStyle.field(hint, icon),
    );
  }
}
