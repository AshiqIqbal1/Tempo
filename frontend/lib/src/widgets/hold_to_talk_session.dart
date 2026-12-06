import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/consent.dart';
import 'package:tempo/src/assistant/dictation.dart';

/// Where the microphone is, from a finger coming down to the words landing in
/// the box.
enum HoldMic {
  idle,

  /// Held long enough to be a hold; the permission and the recognizer are
  /// being checked.
  starting,
  listening,

  /// Let go; the recognizer has a moment to deliver its last words.
  finishing,
}

/// What the line under the box says.
class HoldMessage {
  const HoldMessage(this.text, this.icon, {this.settings = false});

  final String text;
  final IconData icon;

  /// Offers Open settings.
  final bool settings;
}

const _hint = HoldMessage('Hold to talk', Icons.mic_none_rounded);

/// The hold-to-talk behaviour of a page with a text box and a
/// [HoldToTalkButton]: hold to listen with the words showing live in the box,
/// let go to take them, a tap for the hint, a cancelled touch to throw them
/// away, and the permission and recognizer paths.
///
/// The page gives the box ([holdText], [holdFocus]) and what happens to the
/// final words ([holdAccept]). It wires [holdDown], [holdUp], [holdCancel],
/// [holdTapHint] and [holdToggle] to the button, calls [holdListen] while it
/// builds, [holdLifecycle] from its lifecycle observer and [holdDispose] when
/// it goes.
mixin HoldToTalkSession<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  /// A press shorter than this is a tap, which only gives the hint.
  static const _holdAfter = Duration(milliseconds: 250);
  static const _noteFor = Duration(seconds: 3);

  HoldMic holdMic = HoldMic.idle;
  HoldMessage? holdMessage;
  Timer? _armTimer;
  Timer? _noteTimer;

  /// A finger is on the microphone.
  bool _pressed = false;

  /// A screen reader started this listen, so only it stops it.
  bool _latched = false;

  /// What the box said before the microphone changed it.
  String _before = '';

  TextEditingController get holdText;
  FocusNode get holdFocus;

  /// The final words are in hand: the page puts them to use.
  void holdAccept(String words);

  /// The box went back to [text] after a hold that gave nothing.
  void holdRestored(String text) {}

  /// The person has not agreed to what the assistant sends yet, so nothing
  /// was started.
  void holdNeedsConsent() {}

  Dictation get _dictation => ref.read(dictationControllerProvider.notifier);

  /// The microphone is on, or about to be: the button shows it.
  bool get holdActive =>
      holdMic == HoldMic.starting || holdMic == HoldMic.listening;

  /// The line under the box: "Listening..." while the microphone is on, or the
  /// last thing it had to say.
  HoldMessage? get holdLine => holdMic == HoldMic.listening
      ? const HoldMessage('Listening...', Icons.mic_rounded)
      : holdMic == HoldMic.idle
      ? holdMessage
      : null;

  /// Opens settings for the line's Open settings button.
  void holdOpenSettings() => unawaited(_dictation.openSettings());

  /// Call while building, to hear the recognizer.
  void holdListen() {
    ref.listen<DictationState>(dictationControllerProvider, _onDictation);
  }

  void holdDispose() {
    _armTimer?.cancel();
    _noteTimer?.cancel();
  }

  /// The app leaving the front loses the finger and the microphone.
  void holdLifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    _pressed = false;
    _discard();
  }

  void holdDown() {
    if (!mounted || _latched) return;
    _pressed = true;
    _noteTimer?.cancel();
    setState(() => holdMessage = null);
    // A second hold right after the first: the first words are taken as they
    // stand, and the recognizer is free again.
    if (holdMic == HoldMic.finishing) _settleNow();
    _armTimer?.cancel();
    _armTimer = Timer(_holdAfter, () {
      _armTimer = null;
      if (mounted && _pressed) _begin();
    });
  }

  void holdUp() {
    if (!mounted || _latched) return;
    _pressed = false;
    final tap = _armTimer?.isActive ?? false;
    _armTimer?.cancel();
    _armTimer = null;
    if (tap) {
      _say(_hint);
    } else {
      _release();
    }
  }

  /// The system took the touch: stop and throw away what was heard.
  void holdCancel() {
    if (!mounted || _latched) return;
    _pressed = false;
    _discard();
  }

  /// A screen reader's way to start and stop, with no finger to hold.
  void holdToggle() {
    switch (holdMic) {
      case HoldMic.idle:
        _armTimer?.cancel();
        _armTimer = null;
        _begin(latch: true);
      case HoldMic.starting:
        _discard();
      case HoldMic.listening:
        _latched = false;
        _release();
      case HoldMic.finishing:
        break;
    }
  }

  void holdTapHint() {
    if (holdMic == HoldMic.idle) _say(_hint);
  }

  /// Starts listening. Until the person has agreed to what the assistant
  /// sends, nothing starts and the page is told.
  void _begin({bool latch = false}) {
    if (holdMic != HoldMic.idle) return;
    final consent = ref.read(assistantConsentProvider).phase;
    if (consent != ConsentPhase.accepted) {
      holdNeedsConsent();
      return;
    }
    _dictation.clear();
    _latched = latch;
    _before = holdText.text;
    holdFocus.unfocus();
    setState(() {
      holdMic = HoldMic.starting;
      holdMessage = null;
    });
    unawaited(_dictation.begin());
  }

  /// The finger lifted: stop listening and take the words the recognizer ends
  /// with.
  void _release() {
    switch (holdMic) {
      case HoldMic.idle || HoldMic.finishing:
        return;
      case HoldMic.starting:
        // Let go before the microphone was on: nothing was heard.
        _discard();
        _say(_hint);
      case HoldMic.listening:
        setState(() => holdMic = HoldMic.finishing);
        unawaited(_dictation.finish());
    }
  }

  /// Takes what is heard so far as the words, and frees the recognizer.
  void _settleNow() {
    final words = ref.read(dictationControllerProvider).text.trim();
    holdMic = HoldMic.idle;
    _latched = false;
    _dictation.clear();
    if (words.isEmpty) {
      _restore();
    } else {
      holdAccept(words);
    }
  }

  /// Stops listening and puts the box back as it was.
  void _discard() {
    _armTimer?.cancel();
    _armTimer = null;
    if (holdMic == HoldMic.idle) return;
    holdMic = HoldMic.idle;
    _latched = false;
    _dictation.clear();
    _restore();
    if (mounted) setState(() {});
  }

  void _restore() {
    if (holdText.text == _before) return;
    holdText.value = TextEditingValue(
      text: _before,
      selection: TextSelection.collapsed(offset: _before.length),
    );
    holdRestored(_before);
  }

  /// The recognizer's words, as they come in while the finger is down.
  void _onDictation(DictationState? prev, DictationState next) {
    if (holdMic == HoldMic.idle) return;
    if (next.listening) {
      if (holdMic == HoldMic.starting) {
        if (!_pressed && !_latched) {
          // The touch went while the microphone was starting up, such as to
          // the phone's permission prompt.
          _discard();
          return;
        }
        setState(() => holdMic = HoldMic.listening);
      }
      final words = next.text;
      if (words.isNotEmpty && words != holdText.text) {
        holdText.value = TextEditingValue(
          text: words,
          selection: TextSelection.collapsed(offset: words.length),
        );
        setState(() {});
      }
      return;
    }
    if (prev?.listening ?? false) {
      _ended(next);
    } else if (holdMic == HoldMic.starting && next.notice != null) {
      _failed(next);
    }
  }

  /// Listening is over. The words are used at once; with none, or with a
  /// failure, the box is as it was and the line says why.
  void _ended(DictationState result) {
    final words = result.text.trim();
    holdMic = HoldMic.idle;
    _latched = false;
    scheduleMicrotask(() {
      if (mounted) _dictation.clear();
    });
    if (result.notice != null && !result.heardNothing) {
      _failed(result);
    } else if (result.heardNothing || words.isEmpty) {
      _restore();
      _say(
        const HoldMessage(
          "I didn't hear anything. Hold to talk and try again.",
          Icons.mic_off_rounded,
        ),
      );
    } else {
      holdAccept(words);
    }
  }

  /// The microphone could not listen, or stopped: the box is as it was.
  void _failed(DictationState result) {
    holdMic = HoldMic.idle;
    _latched = false;
    _restore();
    final off = result.notice == 'Microphone is off';
    _say(
      HoldMessage(
        off ? 'Microphone is off.' : result.notice!,
        Icons.mic_off_rounded,
        settings: off && result.canOpenSettings,
      ),
      keep: off && result.canOpenSettings,
    );
  }

  /// Shows [note] under the box. One with a way to settings stays until the
  /// next press; the others go by themselves.
  void _say(HoldMessage note, {bool keep = false}) {
    _noteTimer?.cancel();
    setState(() => holdMessage = note);
    if (keep) return;
    _noteTimer = Timer(_noteFor, () {
      if (mounted) setState(() => holdMessage = null);
    });
  }
}
