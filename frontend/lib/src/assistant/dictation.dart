import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

class DictationState {
  const DictationState({
    this.text = '',
    this.listening = false,
    this.heardFinal = false,
    this.notice,
    this.canOpenSettings = false,
    this.level = 0,
  });

  /// What has been heard so far, live while the person speaks.
  final String text;
  final bool listening;

  /// The recognizer finished with these words.
  final bool heardFinal;

  /// Why nothing is being heard, in words for the person.
  final String? notice;

  /// The microphone is off and the phone's settings can turn it on.
  final bool canOpenSettings;
  final double level;

  DictationState copyWith({
    String? text,
    bool? listening,
    bool? heardFinal,
    String? notice,
    bool clearNotice = false,
    bool? canOpenSettings,
    double? level,
  }) => DictationState(
    text: text ?? this.text,
    listening: listening ?? this.listening,
    heardFinal: heardFinal ?? this.heardFinal,
    notice: clearNotice ? null : notice ?? this.notice,
    canOpenSettings: canOpenSettings ?? this.canOpenSettings,
    level: level ?? this.level,
  );
}

final dictationControllerProvider =
    NotifierProvider.autoDispose<Dictation, DictationState>(Dictation.new);

/// The microphone button of the chat box: speech into the box, for the person
/// to read, fix and send. Nothing is sent from here.
class Dictation extends AutoDisposeNotifier<DictationState> {
  late SpeechInput _input;
  late MicPermission _mic;
  int _id = 0;
  bool _disposed = false;

  @override
  DictationState build() {
    _id = 0;
    _disposed = false;
    _input = ref.read(speechInputProvider);
    _mic = ref.read(micPermissionProvider);
    ref.onDispose(() {
      _disposed = true;
      _id++;
      unawaited(_input.cancel());
    });
    return const DictationState();
  }

  void _set(DictationState next) {
    if (!_disposed) state = next;
  }

  /// The microphone button: starts listening, or stops and keeps the words.
  Future<void> toggle() async {
    if (state.listening) {
      _id++;
      await _input.stop();
      _set(state.copyWith(listening: false, level: 0));
      return;
    }
    await _start();
  }

  Future<void> _start() async {
    final id = ++_id;
    var status = await _mic.status();
    if (id != _id || _disposed) return;
    if (status == MicStatus.denied && !ref.read(micPromptRefusedProvider)) {
      status = await _mic.request();
      if (id != _id || _disposed) return;
      if (status != MicStatus.granted) {
        ref.read(micPromptRefusedProvider.notifier).state = true;
      }
    }
    if (status != MicStatus.granted) {
      _set(
        state.copyWith(
          notice: 'Microphone is off',
          canOpenSettings: true,
          listening: false,
        ),
      );
      return;
    }
    final ready = await _input.initialize();
    if (id != _id || _disposed) return;
    if (!ready) {
      _set(
        state.copyWith(
          notice: "The phone's speech recognition isn't available",
          canOpenSettings: false,
        ),
      );
      return;
    }
    _set(
      DictationState(listening: true, text: state.heardFinal ? '' : state.text),
    );
    unawaited(
      _input.listen(
        onHeard: (heard) {
          if (id != _id) return;
          _set(
            state.copyWith(
              text: heard.text,
              heardFinal: heard.isFinal,
              listening: !heard.isFinal,
              clearNotice: true,
            ),
          );
        },
        onEnd: (end) {
          if (id != _id) return;
          _id++;
          switch (end) {
            case SpeechEnd.finished:
              _set(state.copyWith(listening: false, level: 0));
            case SpeechEnd.nothingHeard:
              _set(
                state.copyWith(
                  listening: false,
                  level: 0,
                  notice: "I didn't catch that. Tap the mic to try again.",
                ),
              );
            case SpeechEnd.failed:
              _set(
                state.copyWith(
                  listening: false,
                  level: 0,
                  notice: "The phone's speech recognition isn't working now",
                ),
              );
          }
        },
        onLevel: (level) {
          if (id == _id) _set(state.copyWith(level: level));
        },
      ),
    );
  }

  /// Forgets the words and any notice, and stops listening.
  void clear() {
    _id++;
    unawaited(_input.cancel());
    _set(const DictationState());
  }

  Future<void> openSettings() => _mic.openSettings();
}
