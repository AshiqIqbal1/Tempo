import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/mfa_ports.dart';
import 'package:tempo/src/auth/mfa_repository.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/page_header.dart';
import 'package:tempo/src/widgets/settings_group.dart';

/// The key written in groups of four, as authenticator apps show it:
/// `JBSWY3DPEHPK3PXP` becomes `JBSW Y3DP EHPK 3PXP`.
String groupedSecret(String secret) => [
  for (var i = 0; i < secret.length; i += 4)
    secret.substring(i, i + 4 > secret.length ? secret.length : i + 4),
].join(' ');

/// "Too many wrong codes. Try again in 14 minutes." from the server's
/// `Retry-After`, which is more exact than the minutes in its message by the
/// time a person reads it.
String lockedMessage(Duration wait) {
  final seconds = wait.inSeconds < 1 ? 1 : wait.inSeconds;
  if (seconds < 60) {
    return 'Too many wrong codes. Try again in $seconds '
        '${seconds == 1 ? 'second' : 'seconds'}.';
  }
  final minutes = (seconds / 60).ceil();
  return 'Too many wrong codes. Try again in $minutes '
      '${minutes == 1 ? 'minute' : 'minutes'}.';
}

/// What to show for a failed call. A lockout is worded from `Retry-After`;
/// anything else is the server's own message, or the data layer's for a
/// dropped connection.
String _problem(Object error) {
  if (error is HttpStatusException && error.code == 'mfa_locked') {
    final wait = error.retryAfter;
    if (wait != null) return lockedMessage(wait);
  }
  return describeError(error);
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String _date(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';

enum _Step {
  loading,
  loadFailed,
  off,
  on,
  password,
  key,
  codes,
  regenerate,
  disable,
}

/// Settings > Account > Two-step verification: whether it is on, setting it up
/// with an authenticator app, the backup codes, and turning it off.
///
/// The key and the backup codes live only in this page's state while they are
/// on the screen. They are not logged, saved or kept by a provider, the window
/// is kept out of screenshots while they show, and a copy on the clipboard is
/// cleared after a minute and when the page is left.
///
/// With [forced] it is the screen an administrator is held on when the server
/// requires two-step verification of administrators and theirs is not set up
/// (`mfa_enrollment_required`). It is the same setup, steps and code, but it
/// opens on the password, says why, cannot be backed out of, offers Sign out
/// instead, and lets the person into the app once the backup codes are saved.
class TwoStepPage extends ConsumerStatefulWidget {
  const TwoStepPage({super.key, this.forced = false});

  /// Whether this is the forced setup rather than the Settings page.
  final bool forced;

  @override
  ConsumerState<TwoStepPage> createState() => _TwoStepPageState();
}

class _TwoStepPageState extends ConsumerState<TwoStepPage>
    with WidgetsBindingObserver {
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _stepPassword = TextEditingController();
  final _stepCode = TextEditingController();

  // Taken in initState, so dispose can still reach them.
  late final SecureScreen _secure;
  late final SensitiveClipboard _clipboard;

  _Step _step = _Step.loading;
  MfaStatus? _status;
  MfaEnrollment? _enrollment;
  List<String>? _backupCodes;
  bool _saved = false;
  bool _busy = false;
  String? _error;
  String? _note;
  String? _launchNote;
  String? _copied;

  @override
  void initState() {
    super.initState();
    _secure = ref.read(secureScreenProvider);
    _clipboard = ref.read(sensitiveClipboardProvider);
    if (widget.forced) WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _password.dispose();
    _code.dispose();
    _stepPassword.dispose();
    _stepCode.dispose();
    _enrollment = null;
    _backupCodes = null;
    _secure.set(false);
    _clipboard.clear();
    super.dispose();
  }

  /// Moves to [step] and drops what the step left behind. Call inside
  /// setState.
  void _go(_Step step, {String? error, String? note}) {
    final secret = step == _Step.key || step == _Step.codes;
    if (secret != (_step == _Step.key || _step == _Step.codes)) {
      _secure.set(secret);
    }
    _step = step;
    _error = error;
    _note = note;
    _launchNote = null;
    _copied = null;
    if (step != _Step.password) _password.clear();
    if (step != _Step.key) _code.clear();
    if (step != _Step.regenerate && step != _Step.disable) {
      _stepPassword.clear();
      _stepCode.clear();
    }
    if (step != _Step.key && step != _Step.codes) {
      _enrollment = null;
    }
    if (step != _Step.codes) {
      _backupCodes = null;
      _saved = false;
    }
  }

  Future<void> _load({String? note, String? snack}) async {
    setState(() {
      _go(_Step.loading, note: note);
      _status = null;
    });
    try {
      final status = await ref.read(mfaRepositoryProvider).status();
      if (!mounted) return;
      if (widget.forced && _noLongerRequired(status)) {
        _leave();
        return;
      }
      setState(() {
        _status = status;
        _go(
          status.enabled
              ? _Step.on
              : widget.forced
              ? _Step.password
              : _Step.off,
          note: note,
        );
      });
      if (snack != null) _snack(snack);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _go(_Step.loadFailed, error: _problem(e));
      });
    }
  }

  /// Whether the server has stopped asking this admin to set it up: it is on
  /// already (done on another phone), or the operator switched the policy off.
  /// A server that does not say is taken at its word that it asked.
  bool _noLongerRequired(MfaStatus status) =>
      status.enabled || status.enrollmentRequired == false;

  /// Lets the admin into the app. The gate swaps this screen for the library.
  void _leave() => ref.read(authProvider.notifier).enrollmentDone();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _recheck();
  }

  /// Asks again whether the setup is still required, when the person comes back
  /// to the app. Only before a key is on screen: a setup that is under way is
  /// not taken away from them, and what they typed is not wiped.
  Future<void> _recheck() async {
    if (!widget.forced || _busy) return;
    if (_step != _Step.password && _step != _Step.loadFailed) return;
    try {
      final status = await ref.read(mfaRepositoryProvider).status();
      if (!mounted || (_step != _Step.password && _step != _Step.loadFailed)) {
        return;
      }
      if (_noLongerRequired(status)) _leave();
    } on Object {
      // Offline: the screen stays as it is, and the next try finds out.
    }
  }

  Future<void> _signOut() async {
    if (_step == _Step.codes && !_saved) {
      final out = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Sign out without saving?'),
          content: const Text(
            'Two-step verification is on now, and your backup codes are shown '
            'only this once. Without them you will need your authenticator '
            'app to sign in.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Stay'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Sign out anyway'),
            ),
          ],
        ),
      );
      if (out != true || !mounted) return;
    }
    await ref.read(authProvider.notifier).signOut();
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Runs [call] with the busy flag, and turns its failure into [_error]. The
  /// codes of the server that mean the state moved on are handled by
  /// [onCode], which returns true when it dealt with it.
  Future<void> _run(
    Future<void> Function() call, {
    bool Function(HttpStatusException e)? onCode,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await call();
    } on HttpStatusException catch (e) {
      if (!mounted) return;
      if (onCode != null && onCode(e)) return;
      setState(() {
        _busy = false;
        _error = _problem(e);
      });
      return;
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _problem(e);
      });
      return;
    }
    if (mounted) setState(() => _busy = false);
  }

  /// "Two-step verification is already on" and "is not on" mean this phone's
  /// picture is stale: read the status again and show it.
  bool _staleStatus(HttpStatusException e) {
    if (e.code != 'mfa_already_enabled' && e.code != 'mfa_not_enabled') {
      return false;
    }
    setState(() => _busy = false);
    _load(note: e.message);
    return true;
  }

  // ---- enrolling ----

  Future<void> _start() => _run(() async {
    final password = _password.text;
    if (password.isEmpty) {
      setState(() => _error = 'Enter your password.');
      return;
    }
    final enrollment = await ref
        .read(mfaRepositoryProvider)
        .startEnrollment(password);
    if (!mounted) return;
    setState(() {
      _enrollment = enrollment;
      _go(_Step.key);
      _enrollment = enrollment;
    });
  }, onCode: _staleStatus);

  Future<void> _confirm() => _run(
    () async {
      final code = _code.text;
      if (code.length != 6) {
        setState(
          () => _error = 'Enter the 6-digit code from your authenticator app.',
        );
        return;
      }
      final codes = await ref
          .read(mfaRepositoryProvider)
          .confirmEnrollment(code);
      if (!mounted) return;
      setState(() {
        _go(_Step.codes);
        _backupCodes = codes;
      });
    },
    onCode: (e) {
      if (e.code == 'mfa_enrollment_expired' ||
          e.code == 'mfa_no_pending_enrollment') {
        setState(() {
          _busy = false;
          _go(_Step.password, error: e.message);
        });
        return true;
      }
      return _staleStatus(e);
    },
  );

  Future<void> _openApp() async {
    final uri = _enrollment?.uri;
    if (uri == null) return;
    final opened = await ref.read(authenticatorLauncherProvider).open(uri);
    if (!mounted) return;
    setState(
      () => _launchNote = opened
          ? null
          : 'No authenticator app opened. Open your authenticator app, add a '
                'new account, and copy the key below into it.',
    );
  }

  Future<void> _copy(String text, String done) async {
    await _clipboard.copy(text);
    if (!mounted) return;
    setState(() => _copied = done);
  }

  void _finishCodes() {
    _clipboard.clear();
    if (widget.forced) {
      _leave();
      return;
    }
    _load();
  }

  // ---- managing ----

  Future<void> _stepUp({required bool disable}) => _run(() async {
    final password = _stepPassword.text;
    final code = _stepCode.text.trim();
    if (password.isEmpty) {
      setState(() => _error = 'Enter your password.');
      return;
    }
    if (code.isEmpty) {
      setState(
        () => _error =
            'Enter the 6-digit code from your authenticator app, or one of '
            'your backup codes.',
      );
      return;
    }
    final repo = ref.read(mfaRepositoryProvider);
    if (disable) {
      await repo.disable(password: password, code: code);
      if (!mounted) return;
      await _load(snack: 'Two-step verification is off');
    } else {
      final codes = await repo.regenerateBackupCodes(
        password: password,
        code: code,
      );
      if (!mounted) return;
      setState(() {
        _go(_Step.codes);
        _backupCodes = codes;
      });
    }
  }, onCode: _staleStatus);

  // ---- building ----

  @override
  Widget build(BuildContext context) {
    final blocked = _step == _Step.codes && !_saved;
    final forced = widget.forced;
    return PopScope(
      canPop: !forced && !blocked,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && blocked) {
          setState(
            () => _error =
                'Save your backup codes first. Tick the box below once you '
                'have.',
          );
        }
      },
      child: Scaffold(
        key: forced ? const Key('forced-enrollment') : null,
        body: SafeArea(
          child: ListView(
            padding: EdgeInsets.only(bottom: TempoTokens.space.lg),
            children: [
              if (forced)
                ..._forcedHeader()
              else
                const PageHeader(title: 'Two-step verification'),
              ..._body(context),
            ],
          ),
        ),
      ),
    );
  }

  /// The top of the forced setup: no way back, Sign out instead, and why.
  List<Widget> _forcedHeader() => [
    PageHeader(
      title: 'Set up two-step verification',
      showBack: false,
      actions: [
        TextButton(
          key: const Key('forced-enrollment-sign-out'),
          onPressed: _signOut,
          child: const Text('Sign out'),
        ),
      ],
    ),
    _pad(
      _text(
        'This server requires administrators to use two-step verification. '
        'Set it up to keep using Tempo. It takes a minute and needs an '
        'authenticator app on your phone, such as Google Authenticator, Aegis '
        'or 2FAS. If you would rather not now, you can sign out.',
        key: const Key('forced-enrollment-why'),
        secondary: false,
      ),
      top: TempoTokens.space.sm,
    ),
  ];

  List<Widget> _body(BuildContext context) => switch (_step) {
    _Step.loading => [
      Padding(
        padding: EdgeInsets.all(TempoTokens.space.xl),
        child: const Center(child: CircularProgressIndicator()),
      ),
    ],
    _Step.loadFailed => _loadFailed(context),
    _Step.off => _off(context),
    _Step.on => _on(context),
    _Step.password => _passwordStep(context),
    _Step.key => _keyStep(context),
    _Step.codes => _codesStep(context),
    _Step.regenerate => _stepUpForm(context, disable: false),
    _Step.disable => _stepUpForm(context, disable: true),
  };

  Widget _pad(Widget child, {double top = 0}) => Padding(
    padding: EdgeInsets.fromLTRB(
      TempoTokens.size.gutter,
      top,
      TempoTokens.size.gutter,
      0,
    ),
    child: child,
  );

  Widget _text(String text, {Key? key, bool secondary = true, Color? color}) {
    final c = context.colors;
    return Text(
      text,
      key: key,
      style: TempoTokens.type.bodySmall.copyWith(
        color: color ?? (secondary ? c.textSecondary : c.text),
      ),
    );
  }

  Widget _errorText() {
    final error = _error;
    if (error == null) return const SizedBox.shrink();
    return _pad(
      Semantics(
        liveRegion: true,
        child: _text(
          error,
          key: const Key('two-step-error'),
          color: context.colors.warn,
        ),
      ),
      top: TempoTokens.space.sm,
    );
  }

  /// Says what was copied, in place, where a snack bar would cover the
  /// buttons below.
  Widget _copiedText() {
    final copied = _copied;
    if (copied == null) return const SizedBox.shrink();
    return _pad(
      Semantics(
        liveRegion: true,
        child: _text(copied, key: const Key('two-step-copied')),
      ),
      top: TempoTokens.space.xs,
    );
  }

  Widget _noteText() {
    final note = _note;
    if (note == null) return const SizedBox.shrink();
    return _pad(
      _text(note, key: const Key('two-step-note')),
      top: TempoTokens.space.sm,
    );
  }

  Widget _busyChild(String label) => _busy
      ? SizedBox.square(
          dimension: TempoTokens.size.icon,
          child: CircularProgressIndicator(
            strokeWidth: TempoTokens.size.spinnerStroke,
          ),
        )
      : Text(label);

  List<Widget> _loadFailed(BuildContext context) => [
    _pad(_text(_error ?? 'Something went wrong'), top: TempoTokens.space.md),
    _pad(
      PillButton(label: 'Retry', icon: Icons.refresh_rounded, onPressed: _load),
      top: TempoTokens.space.md,
    ),
  ];

  List<Widget> _off(BuildContext context) => [
    SettingsGroup(
      label: 'Status',
      cardKey: const Key('two-step-group-status'),
      children: [
        SettingsRow(
          icon: Icons.shield_outlined,
          title: 'Two-step verification is off',
          subtitle: 'Signing in needs only your password',
          trailing: const SizedBox.shrink(),
          key: const Key('two-step-status'),
        ),
      ],
    ),
    _noteText(),
    _pad(
      _text(
        'Turn it on to also ask for a 6-digit code from an authenticator app '
        'each time you sign in. You will need an authenticator app on your '
        'phone, such as Google Authenticator, Aegis or 2FAS.',
      ),
      top: TempoTokens.space.md,
    ),
    _pad(
      PillButton(
        key: const Key('two-step-turn-on'),
        label: 'Turn on',
        icon: Icons.shield_outlined,
        onPressed: () => setState(() => _go(_Step.password)),
      ),
      top: TempoTokens.space.md,
    ),
  ];

  List<Widget> _on(BuildContext context) {
    final status = _status!;
    final left = status.backupCodesRemaining;
    final low = left <= 3;
    final at = status.enabledAt;
    return [
      SettingsGroup(
        label: 'Status',
        cardKey: const Key('two-step-group-status'),
        children: [
          SettingsRow(
            key: const Key('two-step-status'),
            icon: Icons.verified_user_outlined,
            title: 'Two-step verification is on',
            subtitle: at == null ? null : 'Since ${_date(at)}',
            trailing: const SizedBox.shrink(),
          ),
          SettingsRow(
            icon: Icons.password_rounded,
            title: 'Backup codes',
            subtitle: '$left backup ${left == 1 ? 'code' : 'codes'} left',
            trailing: const SizedBox.shrink(),
          ),
        ],
      ),
      _noteText(),
      if (low)
        _pad(
          _text(
            left == 0
                ? 'You have no backup codes left. Make new ones so you can '
                      'still sign in if you lose your phone.'
                : 'Only $left left. Make new ones so you can still sign in '
                      'if you lose your phone.',
            key: const Key('two-step-low-codes'),
            color: context.colors.warn,
          ),
          top: TempoTokens.space.md,
        ),
      _pad(
        Wrap(
          spacing: TempoTokens.space.sm,
          runSpacing: TempoTokens.space.sm,
          children: [
            PillButton(
              key: const Key('two-step-regenerate'),
              label: 'Get new backup codes',
              icon: Icons.autorenew_rounded,
              onPressed: () => setState(() => _go(_Step.regenerate)),
            ),
            PillButton(
              key: const Key('two-step-turn-off'),
              label: 'Turn off',
              primary: false,
              onPressed: () => setState(() => _go(_Step.disable)),
            ),
          ],
        ),
        top: TempoTokens.space.md,
      ),
    ];
  }

  Widget _field({
    required String key,
    required TextEditingController controller,
    required String label,
    bool obscure = false,
    TextInputType? keyboardType,
    List<TextInputFormatter>? formatters,
    Iterable<String>? autofill,
    TextCapitalization capitalization = TextCapitalization.none,
    bool last = false,
    VoidCallback? onSubmit,
  }) {
    return _pad(
      TextField(
        key: Key(key),
        controller: controller,
        enabled: !_busy,
        obscureText: obscure,
        autocorrect: false,
        enableSuggestions: false,
        textCapitalization: capitalization,
        autofillHints: autofill,
        keyboardType:
            keyboardType ?? (obscure ? TextInputType.visiblePassword : null),
        inputFormatters: formatters,
        textInputAction: last ? TextInputAction.done : TextInputAction.next,
        onSubmitted: onSubmit == null ? null : (_) => onSubmit(),
        decoration: InputDecoration(labelText: label),
      ),
      top: TempoTokens.space.md,
    );
  }

  List<Widget> _passwordStep(BuildContext context) => [
    _pad(
      _text(
        'Enter your password to start. You will get a key to add to your '
        'authenticator app.',
      ),
      top: TempoTokens.space.sm,
    ),
    _field(
      key: 'two-step-password',
      controller: _password,
      label: 'Password',
      obscure: true,
      autofill: const [AutofillHints.password],
      last: true,
      onSubmit: _start,
    ),
    _errorText(),
    _noteText(),
    _pad(
      Row(
        children: [
          FilledButton(
            key: const Key('two-step-password-submit'),
            onPressed: _busy ? null : _start,
            child: _busyChild('Continue'),
          ),
          if (!widget.forced) ...[
            SizedBox(width: TempoTokens.space.sm),
            TextButton(
              key: const Key('two-step-cancel'),
              onPressed: _busy ? null : () => _load(),
              child: const Text('Cancel'),
            ),
          ],
        ],
      ),
      top: TempoTokens.space.md,
    ),
  ];

  List<Widget> _keyStep(BuildContext context) {
    final enrollment = _enrollment;
    if (enrollment == null) return const [];
    final c = context.colors;
    final grouped = groupedSecret(enrollment.secret);
    return [
      _pad(
        _text(
          'Add this key to your authenticator app, then enter the 6-digit '
          'code it shows.',
        ),
        top: TempoTokens.space.sm,
      ),
      _pad(
        DecoratedBox(
          decoration: BoxDecoration(
            color: c.surface2,
            borderRadius: TempoTokens.radius.cardAll,
          ),
          child: Padding(
            padding: EdgeInsets.all(TempoTokens.space.md),
            child: Semantics(
              label: 'Key: ${enrollment.secret.split('').join(' ')}',
              excludeSemantics: true,
              child: Text(
                grouped,
                key: const Key('two-step-secret'),
                textAlign: TextAlign.center,
                style: TempoTokens.type.titleSmall.copyWith(
                  color: c.text,
                  letterSpacing: 2,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
        top: TempoTokens.space.md,
      ),
      _pad(
        Wrap(
          spacing: TempoTokens.space.sm,
          runSpacing: TempoTokens.space.sm,
          children: [
            PillButton(
              key: const Key('two-step-copy-secret'),
              label: 'Copy key',
              icon: Icons.copy_rounded,
              tonal: true,
              onPressed: () => _copy(enrollment.secret, 'Key copied'),
            ),
            PillButton(
              key: const Key('two-step-open-app'),
              label: 'Open in authenticator app',
              icon: Icons.open_in_new_rounded,
              tonal: true,
              onPressed: _openApp,
            ),
          ],
        ),
        top: TempoTokens.space.sm,
      ),
      _copiedText(),
      if (_launchNote != null)
        _pad(
          Semantics(
            liveRegion: true,
            child: _text(
              _launchNote!,
              key: const Key('two-step-launch-note'),
              color: c.warn,
            ),
          ),
          top: TempoTokens.space.sm,
        ),
      _pad(
        _text(
          'Anyone who sees this key can make your codes, so keep it private. '
          'A copied key leaves the clipboard after a minute.',
        ),
        top: TempoTokens.space.md,
      ),
      _field(
        key: 'two-step-code',
        controller: _code,
        label: '6-digit code',
        keyboardType: TextInputType.number,
        autofill: const [AutofillHints.oneTimeCode],
        formatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(6),
        ],
        last: true,
        onSubmit: _confirm,
      ),
      _errorText(),
      _pad(
        _text(
          'Turning it on signs you out on your other devices. This phone '
          'stays signed in.',
        ),
        top: TempoTokens.space.md,
      ),
      _pad(
        Row(
          children: [
            FilledButton(
              key: const Key('two-step-confirm'),
              onPressed: _busy ? null : _confirm,
              child: _busyChild('Turn on'),
            ),
            SizedBox(width: TempoTokens.space.sm),
            TextButton(
              key: const Key('two-step-start-over'),
              onPressed: _busy
                  ? null
                  : () => setState(() => _go(_Step.password)),
              child: const Text('Start over'),
            ),
          ],
        ),
        top: TempoTokens.space.md,
      ),
    ];
  }

  List<Widget> _codesStep(BuildContext context) {
    final codes = _backupCodes;
    if (codes == null) return const [];
    final c = context.colors;
    return [
      _pad(
        _text(
          'These backup codes are shown only this one time. Each works once if '
          'you cannot use your authenticator app. Keep them somewhere safe, '
          'and not on this phone alone.',
          secondary: false,
        ),
        top: TempoTokens.space.sm,
      ),
      _pad(
        DecoratedBox(
          decoration: BoxDecoration(
            color: c.surface2,
            borderRadius: TempoTokens.radius.cardAll,
          ),
          child: Padding(
            key: const Key('two-step-backup-codes'),
            padding: EdgeInsets.all(TempoTokens.space.md),
            child: Column(
              children: [
                for (final code in codes)
                  Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: TempoTokens.space.xs,
                    ),
                    child: Text(
                      code,
                      style: TempoTokens.type.titleSmall.copyWith(
                        color: c.text,
                        letterSpacing: 1,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        top: TempoTokens.space.md,
      ),
      _pad(
        PillButton(
          key: const Key('two-step-copy-codes'),
          label: 'Copy all codes',
          icon: Icons.copy_rounded,
          tonal: true,
          onPressed: () => _copy(codes.join('\n'), 'Codes copied'),
        ),
        top: TempoTokens.space.sm,
      ),
      _copiedText(),
      _pad(
        _text(
          'A copied list leaves the clipboard after a minute, or when you '
          'tap Done.',
        ),
        top: TempoTokens.space.sm,
      ),
      _errorText(),
      _pad(
        CheckboxListTile(
          key: const Key('two-step-saved'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _saved,
          onChanged: (v) => setState(() => _saved = v ?? false),
          title: Text(
            'I have saved these codes',
            style: TempoTokens.type.bodySmall.copyWith(color: c.text),
          ),
        ),
        top: TempoTokens.space.sm,
      ),
      _pad(
        FilledButton(
          key: const Key('two-step-done'),
          onPressed: _saved ? _finishCodes : null,
          child: const Text('Done'),
        ),
        top: TempoTokens.space.sm,
      ),
    ];
  }

  List<Widget> _stepUpForm(BuildContext context, {required bool disable}) => [
    _pad(
      _text(
        disable
            ? 'Enter your password and a code to turn two-step verification '
                  'off. Turning it off signs you out on your other devices. '
                  'This phone stays signed in.'
            : 'Enter your password and a code to replace your backup codes. '
                  'The old ones stop working at once.',
      ),
      top: TempoTokens.space.sm,
    ),
    _field(
      key: 'two-step-stepup-password',
      controller: _stepPassword,
      label: 'Password',
      obscure: true,
      autofill: const [AutofillHints.password],
    ),
    _field(
      key: 'two-step-stepup-code',
      controller: _stepCode,
      label: 'Authenticator code or backup code',
      autofill: const [AutofillHints.oneTimeCode],
      formatters: [LengthLimitingTextInputFormatter(64)],
      capitalization: TextCapitalization.characters,
      last: true,
      onSubmit: () => _stepUp(disable: disable),
    ),
    _errorText(),
    _pad(
      Row(
        children: [
          FilledButton(
            key: const Key('two-step-stepup-submit'),
            onPressed: _busy ? null : () => _stepUp(disable: disable),
            child: _busyChild(disable ? 'Turn off' : 'Get new codes'),
          ),
          SizedBox(width: TempoTokens.space.sm),
          TextButton(
            key: const Key('two-step-stepup-cancel'),
            onPressed: _busy ? null : () => _load(),
            child: const Text('Cancel'),
          ),
        ],
      ),
      top: TempoTokens.space.md,
    ),
  ];
}
