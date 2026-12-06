import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opening an `otpauth://` link in whatever authenticator app the phone has.
abstract class AuthenticatorLauncher {
  /// Tries to open [link]. False when no app took it. Never throws, and never
  /// reports the link anywhere.
  Future<bool> open(String link);
}

/// The launcher the app uses: `url_launcher`, straight to the launch.
///
/// It does not ask first whether anything can open the link. That check would
/// lean on the phone's package visibility rules, and a launch that finds no
/// app answers false anyway.
class UrlAuthenticatorLauncher implements AuthenticatorLauncher {
  const UrlAuthenticatorLauncher([this._launch = launchUrl]);

  final Future<bool> Function(Uri url, {LaunchMode mode}) _launch;

  @override
  Future<bool> open(String link) async {
    try {
      return await _launch(
        Uri.parse(link),
        mode: LaunchMode.externalApplication,
      );
    } on Object {
      return false;
    }
  }
}

final authenticatorLauncherProvider = Provider<AuthenticatorLauncher>(
  (ref) => const UrlAuthenticatorLauncher(),
);

/// Keeps the window out of screenshots, the recent apps list and screen
/// recordings while a secret or backup codes are on it (Android's
/// `FLAG_SECURE`).
abstract class SecureScreen {
  Future<void> set(bool on);
}

/// The native side is `SecureScreenChannel.kt`. Keep the channel name in step
/// with it. A phone or a test run without it simply goes without the flag.
class ChannelSecureScreen implements SecureScreen {
  const ChannelSecureScreen();

  static const _channel = MethodChannel('tempo/secure_screen');

  @override
  Future<void> set(bool on) async {
    try {
      await _channel.invokeMethod<void>('set', {'on': on});
    } on MissingPluginException {
      // Not Android.
    } on PlatformException {
      // The flag is a precaution; the screen still works without it.
    }
  }
}

final secureScreenProvider = Provider<SecureScreen>(
  (ref) => const ChannelSecureScreen(),
);

/// How long a copied secret may stay on the clipboard.
const sensitiveClipboardLifetime = Duration(seconds: 60);

/// Copies a key or backup codes, and takes them off the clipboard again.
///
/// Flutter cannot mark a copy as sensitive, so the app clears it instead: after
/// [lifetime], and when the person leaves the screen. It only clears what it
/// put there itself, so something the person copied since is left alone. On
/// Android 10 and later an app in the background cannot read the clipboard,
/// so a copy that outlives the app on screen is cleared the next time it can
/// be read.
class SensitiveClipboard {
  SensitiveClipboard({this.lifetime = sensitiveClipboardLifetime});

  final Duration lifetime;
  String? _held;
  Timer? _timer;

  Future<void> copy(String text) async {
    _timer?.cancel();
    _held = text;
    await Clipboard.setData(ClipboardData(text: text));
    _timer = Timer(lifetime, () => unawaited(clear()));
  }

  /// Empties the clipboard if it still holds what [copy] put there.
  Future<void> clear() async {
    _timer?.cancel();
    final held = _held;
    _held = null;
    if (held == null) return;
    try {
      final now = await Clipboard.getData(Clipboard.kTextPlain);
      if (now?.text == held) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    } on Object {
      // The clipboard could not be read, so it is not ours to wipe blindly.
    }
  }
}

final sensitiveClipboardProvider = Provider<SensitiveClipboard>(
  (ref) => SensitiveClipboard(),
);
