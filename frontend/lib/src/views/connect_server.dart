import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/server_probe.dart';
import 'package:tempo/src/api/server_url.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/theme/layout.dart';
import 'package:tempo/src/widgets/tempo_style.dart';

/// The address a `tempo://connect` link wants the first-run connect screen to
/// show, or null.
final connectPrefillProvider = NotifierProvider<ConnectPrefill, String?>(
  ConnectPrefill.new,
);

class ConnectPrefill extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? url) => state = url;
}

/// Asks for the server address, checks it, and saves it.
///
/// Shown on first run by the server gate, and pushed from Settings or from a
/// connect link (with [initialUrl] set to the current server) to change
/// servers. A pushed screen pops itself once the new server is saved.
///
/// [prefillUrl] is an address to show instead of [initialUrl], as written in
/// a link. It is only shown: the person still taps Connect.
class ConnectServerView extends ConsumerStatefulWidget {
  const ConnectServerView({super.key, this.initialUrl, this.prefillUrl});

  final Uri? initialUrl;
  final String? prefillUrl;

  @override
  ConsumerState<ConnectServerView> createState() => _ConnectServerViewState();
}

class _ConnectServerViewState extends ConsumerState<ConnectServerView> {
  late final _controller = TextEditingController(
    text: widget.prefillUrl ?? widget.initialUrl?.toString() ?? '',
  );
  bool _checking = false;
  String? _error;

  /// Bumped on every attempt and on cancel, so a stale answer is ignored.
  int _attempt = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final Uri url;
    try {
      url = normalizeServerUrl(_controller.text);
    } on InvalidServerUrl catch (e) {
      setState(() => _error = e.message);
      return;
    }

    final attempt = ++_attempt;
    setState(() {
      _checking = true;
      _error = null;
    });

    final result = await ref.read(serverProbeProvider).check(url);
    if (!mounted || attempt != _attempt) return;

    if (result is! ServerReachable) {
      setState(() {
        _checking = false;
        _error = result.describe();
      });
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    await ref.read(serverUrlProvider.notifier).save(result.url);
    ref.read(connectPrefillProvider.notifier).set(null);
    if (result.url != url) {
      messenger.showSnackBar(SnackBar(content: Text(result.describe())));
    }
    if (!mounted) return;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
  }

  void _cancel() {
    setState(() {
      _attempt++;
      _checking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    // Pushed over another screen (Settings, a link), so it has a way back.
    final changing = Navigator.canPop(context);

    return Scaffold(
      backgroundColor: TempoStyle.background,
      appBar: changing
          ? AppBar(
              backgroundColor: TempoStyle.background,
              surfaceTintColor: Colors.transparent,
              foregroundColor: Colors.white,
            )
          : null,
      body: SafeArea(
        child: ListView(
          padding: context.formPadding(
            const EdgeInsets.fromLTRB(24, 48, 24, 24),
          ),
          children: [
            const Text('Connect to server', style: TempoStyle.title),
            const SizedBox(height: 8),
            Text(
              'Enter the address of your Tempo server, for example '
              '192.168.1.10:8081 or https://music.example.com.',
              style: TempoStyle.body,
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _controller,
              enabled: !_checking,
              autofocus: !changing,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _connect(),
              style: const TextStyle(color: Colors.white, fontSize: 16),
              decoration: TempoStyle.field(
                'Server address',
                Icons.dns_outlined,
              ),
            ),
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(error, style: TempoStyle.errorText),
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _checking ? null : _connect,
              child: _checking
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Connect'),
            ),
            if (_checking) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: _cancel,
                style: TextButton.styleFrom(foregroundColor: TempoStyle.muted),
                child: const Text('Cancel'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
