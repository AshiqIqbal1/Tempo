import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';
import 'package:tempo/src/widgets/hold_to_talk.dart' show HoldNote;

import '../assistant/fake_voice.dart';
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart'
    show FakeHandler, TestCovers, loadBundledFonts, setPhone;

const _input = Key('assistant-input');
const _mic = Key('assistant-mic');
const _send = Key('assistant-send');
const _tip = 'Hold to talk';
const _noHeard = "I didn't hear anything. Hold to talk and try again.";

/// A recognizer that answers a stop the way the phone's does: with a final
/// result made of everything heard, or with nothing heard.
class _PhoneInput extends FakeSpeechInput {
  String heard = '';

  @override
  void partial(String text) {
    heard = text;
    super.partial(text);
  }

  @override
  Future<void> stop() async {
    await super.stop();
    if (heard.isEmpty) {
      heardNothing();
    } else {
      say(heard);
    }
  }
}

/// A recognizer that does not answer a stop at all.
class _SilentOnStop extends FakeSpeechInput {
  @override
  Future<void> stop() async {
    stops++;
  }
}

List<AssistantEvent> _reply(String text) => [
  const StatusEvent(step: 'thinking', text: 'Thinking'),
  DeltaEvent(text),
  const DoneEvent(conversationId: 1, turns: 1),
];

class _Rig {
  _Rig({MicStatus mic = MicStatus.granted, bool consent = true})
    : ui = AssistantUi(mic: mic, consentAccepted: consent) {
    ui.backend.script = (_) => _reply('Ok.');
  }

  final AssistantUi ui;
  final phone = _PhoneInput();
  int searches = 0;

  FakeMic get micPort => ui.micPort;
}

void _rigTest(
  String name,
  Future<void> Function(WidgetTester tester, _Rig rig) body, {
  MicStatus mic = MicStatus.granted,
  bool consent = true,
}) {
  testWidgets(name, (tester) async {
    final rig = _Rig(mic: mic, consent: consent);
    addTearDown(rig.ui.dispose);
    await body(tester, rig);
  });
}

Future<void> _open(
  WidgetTester tester,
  _Rig rig, {
  double scale = 1,
  FakeSpeechInput? input,
}) async {
  setPhone(tester, textScale: scale);
  await tester.pumpWidget(
    rig.ui.app(
      ChatPage(onUseSearch: () => rig.searches++),
      handler: FakeHandler(),
      extraOverrides: [
        speechInputProvider.overrideWithValue(input ?? rig.phone),
      ],
    ),
  );
  await settleUi(tester);
}

String _field(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(_input)).controller!.text;

Offset _micAt(WidgetTester tester) => tester.getCenter(find.byKey(_mic));

/// Presses the microphone and keeps the finger down until the recognizer is
/// listening.
Future<TestGesture> _press(WidgetTester tester) async {
  final gesture = await tester.startGesture(_micAt(tester));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
  return gesture;
}

Future<void> _after(WidgetTester tester) async {
  await tester.pump();
  await settleUi(tester);
}

void _background(WidgetTester tester) {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  group('hold to talk in the Ask box', () {
    _rigTest('holding listens, and the partial words show in the box', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      expect(rig.phone.listening, isTrue);
      expect(find.text('Listening...'), findsOneWidget);
      // The box stays: the words are written in it.
      expect(find.byKey(_input), findsOneWidget);
      rig.phone.partial('play');
      await tester.pump();
      expect(_field(tester), 'play');
      rig.phone.partial('play some jazz');
      await tester.pump();
      expect(_field(tester), 'play some jazz');
      // Still held: nothing is sent for half a sentence.
      await tester.pump(const Duration(seconds: 1));
      expect(rig.ui.backend.requests, isEmpty);
      await gesture.up();
      await _after(tester);
    });

    _rigTest('letting go keeps the final words and sends them at once', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.phone.partial('play some jazz');
      await tester.pump();
      await gesture.up();
      await _after(tester);
      expect(rig.phone.stops, 1);
      expect(rig.ui.backend.requests.single.message, 'play some jazz');
      // It went the way typing does: the thread has it, the box is empty.
      expect(find.text('play some jazz'), findsOneWidget);
      expect(_field(tester), '');
      expect(find.text('Listening...'), findsNothing);
    });

    _rigTest('the last words come from the final result, not the partial', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.phone.partial('play some');
      await tester.pump();
      rig.phone.heard = 'play some jazz';
      await gesture.up();
      await _after(tester);
      expect(rig.ui.backend.requests.single.message, 'play some jazz');
    });

    _rigTest('a recognizer that answers late is waited for, then dropped', (
      tester,
      rig,
    ) async {
      final quiet = _SilentOnStop();
      await _open(tester, rig, input: quiet);
      final gesture = await _press(tester);
      quiet.partial('rain');
      await tester.pump();
      await gesture.up();
      await tester.pump(const Duration(seconds: 5));
      await _after(tester);
      expect(rig.ui.backend.requests.single.message, 'rain');
    });

    _rigTest('sliding off the button before letting go still sends', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.phone.partial('kadhal songs');
      await tester.pump();
      await gesture.moveBy(const Offset(-200, -300));
      await tester.pump();
      expect(rig.phone.listening, isTrue);
      await gesture.up();
      await _after(tester);
      expect(rig.ui.backend.requests.single.message, 'kadhal songs');
    });

    _rigTest('the mic shows it is listening while held and rests after', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      Icon icon() => tester.widget<Icon>(
        find.descendant(
          of: find.byKey(_mic),
          matching: find.byIcon(Icons.mic_rounded),
        ),
      );
      final idle = icon().color;
      final gesture = await _press(tester);
      expect(icon().color, isNot(idle));
      expect(
        tester.getSize(find.byKey(_mic)).width,
        greaterThanOrEqualTo(TempoTokens.size.minTouch),
      );
      await gesture.up();
      await _after(tester);
      expect(icon().color, idle);
    });

    _rigTest('words typed before the hold are given back when nothing is '
        'heard', (tester, rig) async {
      await _open(tester, rig);
      await tester.enterText(find.byKey(_input), 'play');
      await tester.pump();
      final gesture = await _press(tester);
      await gesture.up();
      await _after(tester);
      expect(_field(tester), 'play');
      expect(rig.ui.backend.requests, isEmpty);
    });
  });

  group('dictated words take the typed path', () {
    _rigTest('a local command said aloud runs on the phone, not the server', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.phone.partial('pause');
      await tester.pump();
      await gesture.up();
      await _after(tester);
      expect(rig.ui.backend.requests, isEmpty);
      expect(find.text('pause'), findsOneWidget);
      expect(_field(tester), '');
    });
  });

  group('a tap on the microphone', () {
    _rigTest('shows "Hold to talk", records and sends nothing', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      await tester.tap(find.byKey(_mic));
      await tester.pump();
      expect(find.text(_tip), findsWidgets);
      expect(
        find.descendant(of: find.byType(HoldNote), matching: find.text(_tip)),
        findsOneWidget,
      );
      expect(rig.phone.listens, 0);
      expect(rig.phone.initializes, 0);
      expect(rig.micPort.requests, 0);
      expect(rig.ui.backend.requests, isEmpty);
      expect(find.byType(VoicePage), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      expect(
        find.descendant(of: find.byType(HoldNote), matching: find.text(_tip)),
        findsNothing,
      );
    });

    _rigTest('leaves typed words alone and does not send them', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      await tester.enterText(find.byKey(_input), 'play');
      await tester.pump();
      await tester.tap(find.byKey(_mic));
      await tester.pump();
      expect(_field(tester), 'play');
      expect(rig.phone.listens, 0);
      expect(rig.ui.backend.requests, isEmpty);
    });
  });

  group('when nothing is heard', () {
    _rigTest('it says so, sends nothing and the box is as it was', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      await tester.enterText(find.byKey(_input), 'play');
      await tester.pump();
      final gesture = await _press(tester);
      await gesture.up();
      await _after(tester);
      expect(find.text(_noHeard), findsOneWidget);
      expect(_field(tester), 'play');
      expect(rig.ui.backend.requests, isEmpty);
    });

    _rigTest('words that showed live are put back when none came final', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      await tester.enterText(find.byKey(_input), 'play');
      await tester.pump();
      final gesture = await _press(tester);
      rig.phone.partial('mm');
      await tester.pump();
      expect(_field(tester), 'mm');
      rig.phone.heardNothing();
      await tester.pump();
      expect(_field(tester), 'play');
      await gesture.up();
      await _after(tester);
      expect(_field(tester), 'play');
      expect(rig.ui.backend.requests, isEmpty);
    });
  });

  group('when the touch is taken away', () {
    _rigTest('a cancelled touch stops and throws the words away', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.phone.partial('play some jazz');
      await tester.pump();
      await gesture.cancel();
      await _after(tester);
      expect(rig.phone.listening, isFalse);
      expect(_field(tester), '');
      expect(rig.ui.backend.requests, isEmpty);
      expect(find.text('Listening...'), findsNothing);
    });

    _rigTest('the app going to the background throws the words away', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.phone.partial('play some jazz');
      await tester.pump();
      _background(tester);
      await _after(tester);
      expect(rig.phone.listening, isFalse);
      expect(_field(tester), '');
      expect(rig.ui.backend.requests, isEmpty);
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await gesture.up();
      await _after(tester);
      expect(rig.ui.backend.requests, isEmpty);
    });

    _rigTest('losing the recognizer mid-hold discards and says so', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.phone.partial('play');
      await tester.pump();
      rig.phone.fail();
      await tester.pump();
      expect(
        find.text("The phone's speech recognition isn't working now"),
        findsOneWidget,
      );
      expect(_field(tester), '');
      await gesture.up();
      await _after(tester);
      expect(rig.ui.backend.requests, isEmpty);
    });
  });

  group('the microphone permission', () {
    _rigTest(
      'is asked once at the first hold, and listening follows',
      (tester, rig) async {
        await _open(tester, rig);
        expect(rig.micPort.requests, 0);
        final gesture = await _press(tester);
        expect(rig.micPort.requests, 1);
        expect(rig.phone.listening, isTrue);
        rig.phone.partial('play jazz');
        await tester.pump();
        await gesture.up();
        await _after(tester);
        expect(rig.ui.backend.requests.single.message, 'play jazz');
      },
      mic: MicStatus.denied,
    );

    _rigTest(
      'a refusal says the microphone is off, with a way to settings',
      (tester, rig) async {
        rig.micPort.answer = MicStatus.denied;
        await _open(tester, rig);
        final gesture = await _press(tester);
        await gesture.up();
        await _after(tester);
        expect(rig.phone.listens, 0);
        expect(find.text('Microphone is off.'), findsOneWidget);
        expect(rig.ui.backend.requests, isEmpty);
        await tester.tap(find.byKey(const Key('assistant-mic-settings')));
        await tester.pump();
        expect(rig.micPort.settingsOpened, 1);
      },
      mic: MicStatus.denied,
    );

    _rigTest('after a refusal the next hold does not ask again', (
      tester,
      rig,
    ) async {
      rig.micPort.answer = MicStatus.denied;
      await _open(tester, rig);
      final first = await _press(tester);
      await first.up();
      await _after(tester);
      final second = await _press(tester);
      await second.up();
      await _after(tester);
      expect(rig.micPort.requests, 1);
      expect(find.text('Microphone is off.'), findsOneWidget);
    }, mic: MicStatus.denied);

    _rigTest(
      'a microphone that is off for good gets the same line',
      (tester, rig) async {
        await _open(tester, rig);
        final gesture = await _press(tester);
        await gesture.up();
        await _after(tester);
        expect(find.text('Microphone is off.'), findsOneWidget);
        expect(find.text('Open settings'), findsOneWidget);
        expect(rig.phone.listens, 0);
      },
      mic: MicStatus.permanentlyDenied,
    );

    _rigTest(
      'letting go while the prompt is up starts nothing afterwards',
      (tester, rig) async {
        await _open(tester, rig);
        final gesture = await tester.startGesture(_micAt(tester));
        await tester.pump(const Duration(milliseconds: 300));
        await gesture.cancel();
        await _after(tester);
        expect(rig.phone.listening, isFalse);
        expect(rig.ui.backend.requests, isEmpty);
      },
      mic: MicStatus.denied,
    );
  });

  group('when speech recognition is not there', () {
    _rigTest('it is said and nothing is sent or crashes', (tester, rig) async {
      rig.phone.canInitialize = false;
      await _open(tester, rig);
      final gesture = await _press(tester);
      expect(
        find.text("The phone's speech recognition isn't available"),
        findsOneWidget,
      );
      await gesture.up();
      await _after(tester);
      expect(rig.phone.listens, 0);
      expect(rig.ui.backend.requests, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('for a screen reader', () {
    _rigTest('the button has a label and long press and tap actions', (
      tester,
      rig,
    ) async {
      final handle = tester.ensureSemantics();
      await _open(tester, rig);
      final data = tester
          .getSemantics(find.bySemanticsLabel(_tip))
          .getSemanticsData();
      expect(data.label, _tip);
      expect(data.hasAction(SemanticsAction.longPress), isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      handle.dispose();
    });

    _rigTest('the long press action starts listening, and again sends', (
      tester,
      rig,
    ) async {
      final handle = tester.ensureSemantics();
      await _open(tester, rig);
      final node = find.semantics.byLabel(_tip);
      tester.semantics.longPress(node);
      await tester.pump();
      await tester.pump();
      expect(rig.phone.listening, isTrue);
      rig.phone.partial('rain songs');
      await tester.pump();
      tester.semantics.longPress(node);
      await _after(tester);
      expect(rig.phone.listening, isFalse);
      expect(rig.ui.backend.requests.single.message, 'rain songs');
      handle.dispose();
    });

    _rigTest('with a screen reader on, a tap starts and a tap sends', (
      tester,
      rig,
    ) async {
      final handle = tester.ensureSemantics();
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await _open(tester, rig);
      final node = find.semantics.byLabel(_tip);
      tester.semantics.tap(node);
      await tester.pump();
      await tester.pump();
      expect(rig.phone.listening, isTrue);
      rig.phone.partial('rain songs');
      await tester.pump();
      tester.semantics.tap(node);
      await _after(tester);
      expect(rig.ui.backend.requests.single.message, 'rain songs');
      handle.dispose();
    });

    _rigTest('with no screen reader, the tap action only gives the hint', (
      tester,
      rig,
    ) async {
      final handle = tester.ensureSemantics();
      await _open(tester, rig);
      tester.semantics.tap(find.semantics.byLabel(_tip));
      await tester.pump();
      await tester.pump();
      expect(rig.phone.listens, 0);
      expect(
        find.descendant(of: find.byType(HoldNote), matching: find.text(_tip)),
        findsOneWidget,
      );
      handle.dispose();
    });
  });

  group('the page', () {
    _rigTest('the send arrow does not take the mic away mid-hold', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.phone.partial('play');
      await tester.pump();
      // Words in the box bring the send arrow; the held mic stays put.
      expect(find.byKey(_send), findsOneWidget);
      expect(find.byKey(_mic), findsOneWidget);
      expect(rig.phone.listening, isTrue);
      await gesture.up();
      await _after(tester);
    });

    _rigTest('the box and its note fit at 1.3x text', (tester, rig) async {
      await _open(tester, rig, scale: 1.3);
      await tester.tap(find.byKey(_mic));
      await tester.pump();
      final gesture = await _press(tester);
      rig.phone.partial('a long thing to say with many words in it');
      await tester.pump();
      expect(tester.takeException(), isNull);
      await gesture.up();
      await _after(tester);
      expect(tester.takeException(), isNull);
    });
  });
}
