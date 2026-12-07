import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/views/connect_server.dart';

/// The server address in a `tempo://connect?url=...` link, as written, or
/// null when [link] is not a connect link or names no address.
///
/// The address is not checked here. The connect screen checks it when the
/// person taps Connect, so a link never connects by itself.
String? connectLinkTarget(Uri link) {
  if (link.scheme != 'tempo' || link.host != 'connect') return null;
  final url = link.queryParameters['url']?.trim();
  return url == null || url.isEmpty ? null : url;
}

/// Where `tempo://` links opened on the phone come from: the camera app, a
/// browser, or another app. A link that started the app is delivered first.
abstract interface class DeepLinkSource {
  Stream<Uri> get links;
}

/// The links of the phone, through the `app_links` plugin.
class AppLinksSource implements DeepLinkSource {
  AppLinksSource([AppLinks? appLinks]) : _appLinks = appLinks ?? AppLinks();

  final AppLinks _appLinks;

  @override
  Stream<Uri> get links => _appLinks.uriLinkStream.handleError((Object _) {});
}

/// No links at all. The default, so tests and previews never reach the
/// plugin; `main()` swaps in [AppLinksSource].
class NoDeepLinks implements DeepLinkSource {
  const NoDeepLinks();

  @override
  Stream<Uri> get links => const Stream.empty();
}

final deepLinkSourceProvider = Provider<DeepLinkSource>(
  (ref) => const NoDeepLinks(),
);

/// The key of the app's root navigator, so a link can open a screen over
/// whatever is showing.
final rootNavigatorKeyProvider = Provider<GlobalKey<NavigatorState>>(
  (ref) => GlobalKey<NavigatorState>(debugLabel: 'root'),
);

/// Turns a connect link into the connect screen with the address filled in.
///
/// Before a server is saved, the connect screen is already showing, so the
/// address goes to it through [connectPrefillProvider]. Once a server is
/// saved the screen is opened over the app, like the one in Settings, and
/// backing out leaves the app as it was.
class ConnectLinkListener extends ConsumerStatefulWidget {
  const ConnectLinkListener({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ConnectLinkListener> createState() =>
      _ConnectLinkListenerState();
}

class _ConnectLinkListenerState extends ConsumerState<ConnectLinkListener> {
  StreamSubscription<Uri>? _subscription;

  /// The address of the screen this opened and that is still showing, so the
  /// same link delivered twice opens one screen.
  String? _openTarget;

  @override
  void initState() {
    super.initState();
    _subscription = ref.read(deepLinkSourceProvider).links.listen(_onLink);
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _onLink(Uri link) {
    final target = connectLinkTarget(link);
    if (target == null) return;
    if (ref.read(serverUrlProvider) == null) {
      ref.read(connectPrefillProvider.notifier).set(target);
      return;
    }
    if (_openTarget == target) return;
    _open(target);
  }

  void _open(String target) {
    final navigator = ref.read(rootNavigatorKeyProvider).currentState;
    if (navigator == null) {
      // A link that started the app can arrive before the first frame has
      // built the navigator.
      SchedulerBinding.instance
        ..addPostFrameCallback((_) {
          if (mounted) _open(target);
        })
        ..ensureVisualUpdate();
      return;
    }
    _openTarget = target;
    navigator
        .push(
          MaterialPageRoute<void>(
            builder: (_) => ConnectServerView(
              initialUrl: ref.read(serverUrlProvider),
              prefillUrl: target,
            ),
          ),
        )
        .whenComplete(() {
          if (_openTarget == target) _openTarget = null;
        });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
