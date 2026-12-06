import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/data/recent_searches.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';
import 'package:tempo/src/views/search.dart';
import 'package:tempo/src/widgets/top_result_card.dart';

import '../assistant/fake_voice.dart';
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart';

const _tip = 'Hold to talk';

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

class _Server {
  final searches = <String>[];

  Future<http.Response> call(http.Request req) async {
    if (req.url.path == '/tracks/search') {
      searches.add(req.url.queryParameters['q']!);
      return jsonResponse(manyTracks(4));
    }
    return jsonResponse(<Object>[]);
  }
}

class _Rig {
  _Rig({MicStatus mic = MicStatus.granted, bool consent = true})
    : ui = AssistantUi(mic: mic, consentAccepted: consent);

  final AssistantUi ui;
  final input = _PhoneInput();
  final server = _Server();
  final recent = MemoryRecentSearchesStore();
  int asked = 0;

  FakeMic get mic => ui.micPort;
}

void _rigTest(
  String name,
  Future<void> Function(WidgetTester tester, _Rig rig) body, {
  MicStatus mic = MicStatus.granted,
  bool consent = true,
}) {
  testWidgets(name, (tester) {
    final rig = _Rig(mic: mic, consent: consent);
    addTearDown(rig.ui.dispose);
    return http.runWithClient(
      () => body(tester, rig),
      () => MockClient((req) => rig.server.call(req)),
    );
  });
}

Future<void> _open(
  WidgetTester tester,
  _Rig rig, {
  double scale = 1,
  String? initialQuery,
  FakeSpeechInput? input,
}) async {
  setPhone(tester, textScale: scale);
  await tester.pumpWidget(
    host(
      Scaffold(
        body: SearchView(onAsk: () => rig.asked++, initialQuery: initialQuery),
      ),
      handler: FakeHandler(),
      overrides: [
        ...rig.ui.overrides,
        speechInputProvider.overrideWithValue(input ?? rig.input),
        recentSearchesStoreProvider.overrideWithValue(rig.recent),
      ],
    ),
  );
  await settleUi(tester);
}

String _field(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

Offset _mic(WidgetTester tester) => tester.getCenter(find.byTooltip(_tip));

/// Presses the microphone and keeps the finger down until the recognizer is
/// listening.
Future<TestGesture> _press(WidgetTester tester) async {
  final gesture = await tester.startGesture(_mic(tester));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
  return gesture;
}

/// The app goes to the background, the way the phone reports it.
void _background(WidgetTester tester) {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

void _foreground(WidgetTester tester) {
  for (final state in [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

bool _hasFocus(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus;

Future<void> _results(WidgetTester tester) async {
  await tester.pump();
  await settleScreen(tester);
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('hold to talk', () {
    _rigTest(
      'holding listens, and letting go with nothing said searches nothing',
      (tester, rig) async {
        await _open(tester, rig);
        final gesture = await _press(tester);
        expect(rig.input.listening, isTrue);
        expect(rig.input.listens, 1);
        expect(rig.server.searches, isEmpty);

        await gesture.up();
        await _results(tester);
        // Nothing was said yet: nothing is searched, and the box is as it was.
        expect(rig.server.searches, isEmpty);
        expect(_field(tester), '');
      },
    );

    _rigTest('the words show in the field while the finger is down', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.input.partial('night');
      await tester.pump();
      expect(_field(tester), 'night');
      rig.input.partial('night drive');
      await tester.pump();
      expect(_field(tester), 'night drive');
      // Still held: nothing is searched for half a sentence.
      await tester.pump(const Duration(seconds: 1));
      expect(rig.server.searches, isEmpty);
      expect(find.byType(TopResultCard), findsNothing);
      await gesture.up();
      await _results(tester);
    });

    _rigTest('letting go keeps the final words and searches at once', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.input.partial('night drive');
      await tester.pump();
      await gesture.up();
      await _results(tester);
      expect(rig.input.stops, 1);
      expect(_field(tester), 'night drive');
      expect(rig.server.searches, ['night drive']);
      expect(find.byType(TopResultCard), findsOneWidget);
      expect(find.text('Listening...'), findsNothing);
    });

    _rigTest('the last words come from the final result, not the partial', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.input.partial('night');
      await tester.pump();
      // The recognizer has one more word by the time it is told to stop.
      rig.input.heard = 'night drive';
      await gesture.up();
      await _results(tester);
      expect(rig.server.searches, ['night drive']);
      expect(_field(tester), 'night drive');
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
      // The last partial stands in once the recognizer has had its moment.
      await tester.pump(const Duration(seconds: 5));
      await _results(tester);
      expect(rig.server.searches, ['rain']);
      expect(_field(tester), 'rain');
    });

    _rigTest('the listening look shows while held and goes after', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      expect(find.text('Listening...'), findsNothing);
      final idle = tester.widget<Icon>(
        find.descendant(
          of: find.byTooltip(_tip),
          matching: find.byIcon(Icons.mic_rounded),
        ),
      );
      final gesture = await _press(tester);
      expect(find.text('Listening...'), findsOneWidget);
      final live = tester.widget<Icon>(
        find.descendant(
          of: find.byTooltip(_tip),
          matching: find.byIcon(Icons.mic_rounded),
        ),
      );
      expect(live.color, isNot(idle.color));
      expect(
        tester.getSize(find.byTooltip(_tip)).width,
        greaterThanOrEqualTo(TempoTokens.size.minTouch),
      );
      await gesture.up();
      await _results(tester);
      expect(find.text('Listening...'), findsNothing);
    });

    _rigTest('sliding off the button before letting go still counts as a '
        'release', (tester, rig) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.input.partial('kadhal');
      await tester.pump();
      await gesture.moveBy(const Offset(-200, 300));
      await tester.pump();
      expect(rig.input.listening, isTrue);
      await gesture.up();
      await _results(tester);
      expect(rig.server.searches, ['kadhal']);
    });

    _rigTest('a tap shows "Hold to talk" and starts no recording', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      await tester.tap(find.byTooltip(_tip));
      await tester.pump();
      expect(find.text('Hold to talk'), findsOneWidget);
      expect(rig.input.listens, 0);
      expect(rig.input.initializes, 0);
      expect(rig.mic.requests, 0);
      expect(find.byType(VoicePage), findsNothing);
      expect(rig.asked, 0);
      // The hint goes by itself.
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('Hold to talk'), findsNothing);
    });

    _rigTest('a quick tap while words are typed leaves them alone', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      await tester.enterText(find.byType(TextField), 'night');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byTooltip(_tip));
      await tester.pump();
      expect(_field(tester), 'night');
      expect(find.text('Hold to talk'), findsOneWidget);
      expect(rig.input.listens, 0);
    });
  });

  group('when nothing is heard', () {
    _rigTest('it says so and the field is as it was', (tester, rig) async {
      await _open(tester, rig, initialQuery: 'roja');
      await _results(tester);
      final before = rig.server.searches.length;
      final gesture = await _press(tester);
      await gesture.up();
      await _results(tester);
      expect(
        find.text("I didn't hear anything. Hold to talk and try again."),
        findsOneWidget,
      );
      expect(_field(tester), 'roja');
      expect(rig.server.searches.length, before);
    });

    _rigTest('words that showed live are put back when nothing final came', (
      tester,
      rig,
    ) async {
      await _open(tester, rig, initialQuery: 'roja');
      await _results(tester);
      final gesture = await _press(tester);
      rig.input.partial('mm');
      await tester.pump();
      expect(_field(tester), 'mm');
      // The recognizer gives up while the finger is still down.
      rig.input.heardNothing();
      await tester.pump();
      expect(_field(tester), 'roja');
      await gesture.up();
      await _results(tester);
      expect(_field(tester), 'roja');
    });
  });

  group('when the touch is taken away', () {
    _rigTest('a cancelled touch stops and throws the words away', (
      tester,
      rig,
    ) async {
      await _open(tester, rig, initialQuery: 'roja');
      await _results(tester);
      final before = rig.server.searches.length;
      final gesture = await _press(tester);
      rig.input.partial('night drive');
      await tester.pump();
      await gesture.cancel();
      await _results(tester);
      expect(rig.input.listening, isFalse);
      expect(_field(tester), 'roja');
      expect(rig.server.searches.length, before);
      expect(find.text('Listening...'), findsNothing);
    });

    _rigTest('the app going to the background throws the words away', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.input.partial('night drive');
      await tester.pump();
      _background(tester);
      await _results(tester);
      expect(rig.input.listening, isFalse);
      expect(_field(tester), '');
      expect(rig.server.searches, isEmpty);
      _foreground(tester);
      await gesture.up();
      await _results(tester);
      expect(rig.server.searches, isEmpty);
    });

    _rigTest('losing the microphone mid-hold discards and says so', (
      tester,
      rig,
    ) async {
      await _open(tester, rig, initialQuery: 'roja');
      await _results(tester);
      final before = rig.server.searches.length;
      final gesture = await _press(tester);
      rig.input.partial('night');
      await tester.pump();
      rig.input.fail();
      await tester.pump();
      expect(
        find.text("The phone's speech recognition isn't working now"),
        findsOneWidget,
      );
      expect(_field(tester), 'roja');
      await gesture.up();
      await _results(tester);
      expect(rig.server.searches.length, before);
      expect(_field(tester), 'roja');
    });

    _rigTest('leaving the page mid-hold lets go of the microphone', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      expect(rig.input.listening, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(rig.input.listening, isFalse);
      expect(rig.input.cancels, greaterThan(0));
      await gesture.up();
    });
  });

  group('the microphone permission', () {
    _rigTest(
      'is asked once at the first hold, and listening follows',
      (tester, rig) async {
        await _open(tester, rig);
        expect(rig.mic.requests, 0);
        final gesture = await _press(tester);
        expect(rig.mic.requests, 1);
        expect(rig.input.listening, isTrue);
        rig.input.partial('roja');
        await tester.pump();
        await gesture.up();
        await _results(tester);
        expect(rig.server.searches, ['roja']);
        // Next time it is already allowed.
        final again = await _press(tester);
        await again.up();
        await _results(tester);
        expect(rig.mic.requests, 1);
      },
      mic: MicStatus.denied,
    );

    _rigTest(
      'a refusal says the microphone is off, with a way to settings',
      (tester, rig) async {
        rig.mic.answer = MicStatus.denied;
        await _open(tester, rig, initialQuery: 'roja');
        await _results(tester);
        final before = rig.server.searches.length;
        final gesture = await _press(tester);
        await gesture.up();
        await _results(tester);
        expect(rig.input.listens, 0);
        expect(find.text('Microphone is off.'), findsOneWidget);
        expect(_field(tester), 'roja');
        expect(rig.server.searches.length, before);
        await tester.tap(find.text('Open settings'));
        await tester.pump();
        expect(rig.mic.settingsOpened, 1);
      },
      mic: MicStatus.denied,
    );

    _rigTest('after a refusal the next hold does not ask again', (
      tester,
      rig,
    ) async {
      rig.mic.answer = MicStatus.denied;
      await _open(tester, rig);
      final first = await _press(tester);
      await first.up();
      await _results(tester);
      expect(rig.mic.requests, 1);
      final second = await _press(tester);
      await second.up();
      await _results(tester);
      expect(rig.mic.requests, 1);
      expect(find.text('Microphone is off.'), findsOneWidget);
    }, mic: MicStatus.denied);

    _rigTest(
      'a microphone that is off for good gets the same line',
      (tester, rig) async {
        await _open(tester, rig);
        final gesture = await _press(tester);
        await gesture.up();
        await _results(tester);
        expect(find.text('Microphone is off.'), findsOneWidget);
        expect(find.text('Open settings'), findsOneWidget);
        expect(rig.input.listens, 0);
      },
      mic: MicStatus.permanentlyDenied,
    );

    _rigTest(
      'letting go while the prompt is up starts nothing afterwards',
      (tester, rig) async {
        await _open(tester, rig);
        final gesture = await tester.startGesture(_mic(tester));
        await tester.pump(const Duration(milliseconds: 300));
        // The phone's prompt takes the touch.
        await gesture.cancel();
        await _results(tester);
        expect(rig.input.listening, isFalse);
        expect(rig.server.searches, isEmpty);
      },
      mic: MicStatus.denied,
    );

    _rigTest('before the person has agreed, a hold opens the Assistant tab and '
        'records nothing', (tester, rig) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      await gesture.up();
      await _results(tester);
      expect(rig.asked, 1);
      expect(rig.input.listens, 0);
      expect(rig.input.initializes, 0);
      expect(rig.mic.requests, 0);
      expect(rig.ui.backend.requests, isEmpty);
      expect(find.byType(VoicePage), findsNothing);
    }, consent: false);
  });

  group('when speech recognition is not there', () {
    _rigTest('it is said on the phone and nothing crashes', (
      tester,
      rig,
    ) async {
      rig.input.canInitialize = false;
      await _open(tester, rig, initialQuery: 'roja');
      await _results(tester);
      final before = rig.server.searches.length;
      final gesture = await _press(tester);
      expect(
        find.text("The phone's speech recognition isn't available"),
        findsOneWidget,
      );
      await gesture.up();
      await _results(tester);
      expect(rig.input.listens, 0);
      expect(_field(tester), 'roja');
      expect(rig.server.searches.length, before);
      expect(tester.takeException(), isNull);
    });

    _rigTest('a recognizer that fails to start is said too', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.input.fail();
      await tester.pump();
      expect(
        find.text("The phone's speech recognition isn't working now"),
        findsOneWidget,
      );
      await gesture.up();
      await _results(tester);
      expect(rig.server.searches, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('a second hold right after the first', () {
    _rigTest('the first words are searched and the second hold listens', (
      tester,
      rig,
    ) async {
      final slow = _SilentOnStop();
      await _open(tester, rig, input: slow);
      final first = await _press(tester);
      slow.partial('rain');
      await tester.pump();
      await first.up();
      // The recognizer has not answered yet; the person holds again.
      final second = await _press(tester);
      await _results(tester);
      expect(rig.server.searches, ['rain']);
      expect(slow.listening, isTrue);
      expect(slow.listens, 2);
      slow.partial('night');
      await tester.pump();
      expect(_field(tester), 'night');
      await second.up();
      await tester.pump(const Duration(seconds: 5));
      await _results(tester);
      expect(rig.server.searches, ['rain', 'night']);
    });

    _rigTest('two quick holds in a row each search', (tester, rig) async {
      await _open(tester, rig);
      final first = await _press(tester);
      rig.input.partial('rain');
      await tester.pump();
      await first.up();
      final second = await _press(tester);
      rig.input.partial('night');
      await tester.pump();
      await second.up();
      await _results(tester);
      expect(rig.server.searches, ['rain', 'night']);
      expect(_field(tester), 'night');
    });
  });

  group('the keyboard', () {
    _rigTest('open: it goes away while holding, and the results show', (
      tester,
      rig,
    ) async {
      await _open(tester, rig);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(_hasFocus(tester), isTrue);
      final gesture = await _press(tester);
      expect(_hasFocus(tester), isFalse);
      rig.input.partial('rain');
      await tester.pump();
      await gesture.up();
      await _results(tester);
      expect(rig.server.searches, ['rain']);
      expect(find.byType(TopResultCard), findsOneWidget);
    });

    _rigTest('closed: a tap or a hold on the button does not open it', (
      tester,
      rig,
    ) async {
      await _open(tester, rig, initialQuery: 'roja');
      await _results(tester);
      expect(_hasFocus(tester), isFalse);
      await tester.tap(find.byTooltip(_tip));
      await tester.pump();
      expect(_hasFocus(tester), isFalse);
      final gesture = await _press(tester);
      rig.input.partial('rain');
      await tester.pump(const Duration(seconds: 1));
      await gesture.up();
      await _results(tester);
      expect(_hasFocus(tester), isFalse);
      expect(rig.server.searches.last, 'rain');
    });

    _rigTest('a tap with the keyboard open keeps it open', (tester, rig) async {
      await _open(tester, rig);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.tap(find.byTooltip(_tip));
      await tester.pump();
      expect(_hasFocus(tester), isTrue);
      expect(find.text('Hold to talk'), findsOneWidget);
    });
  });

  group('for a screen reader', () {
    _rigTest('the button has a label and a long press action', (
      tester,
      rig,
    ) async {
      final handle = tester.ensureSemantics();
      await _open(tester, rig);
      final node = tester.getSemantics(find.bySemanticsLabel(_tip));
      final data = node.getSemanticsData();
      expect(data.label, _tip);
      expect(data.hasAction(SemanticsAction.longPress), isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      handle.dispose();
    });

    _rigTest('the long press action starts listening, and again stops', (
      tester,
      rig,
    ) async {
      final handle = tester.ensureSemantics();
      await _open(tester, rig);
      final node = find.semantics.byLabel(_tip);
      tester.semantics.longPress(node);
      await tester.pump();
      await tester.pump();
      expect(rig.input.listening, isTrue);
      expect(find.text('Listening...'), findsOneWidget);
      rig.input.partial('rain songs');
      await tester.pump();
      tester.semantics.longPress(node);
      await _results(tester);
      expect(rig.input.listening, isFalse);
      expect(rig.server.searches, ['rain songs']);
      handle.dispose();
    });

    _rigTest('with a screen reader on, a tap starts and a tap stops', (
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
      expect(rig.input.listening, isTrue);
      rig.input.partial('rain songs');
      await tester.pump();
      tester.semantics.tap(node);
      await _results(tester);
      expect(rig.input.listening, isFalse);
      expect(rig.server.searches, ['rain songs']);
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
      expect(rig.input.listens, 0);
      expect(find.text('Hold to talk'), findsOneWidget);
      handle.dispose();
    });

    _rigTest('a screen reader double-tap-and-hold works as a hold', (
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
      final gesture = await _press(tester);
      expect(rig.input.listening, isTrue);
      rig.input.partial('rain songs');
      await tester.pump();
      await gesture.up();
      await _results(tester);
      expect(rig.server.searches, ['rain songs']);
      handle.dispose();
    });

    _rigTest('the listening line is announced as a live region', (
      tester,
      rig,
    ) async {
      final handle = tester.ensureSemantics();
      await _open(tester, rig);
      final gesture = await _press(tester);
      final node = tester.getSemantics(find.text('Listening...'));
      expect(node.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
      await gesture.up();
      await _results(tester);
      handle.dispose();
    });
  });

  group('the page', () {
    _rigTest('no recording or words are kept', (tester, rig) async {
      await _open(tester, rig);
      final gesture = await _press(tester);
      rig.input.partial('rain');
      await tester.pump();
      await gesture.up();
      await _results(tester);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().where((k) => k.contains('voice')), isEmpty);
      expect(rig.recent.writes, 0);
    });

    _rigTest('the page and its note fit at 1.3x text', (tester, rig) async {
      await _open(tester, rig, scale: 1.3);
      await tester.tap(find.byTooltip(_tip));
      await tester.pump();
      expect(find.text('Hold to talk'), findsOneWidget);
      final gesture = await _press(tester);
      rig.input.partial('a long search with many words in it');
      await tester.pump();
      expect(tester.takeException(), isNull);
      await gesture.up();
      await _results(tester);
      expect(tester.takeException(), isNull);
    });
  });
}

/// A recognizer that does not answer a stop at all.
class _SilentOnStop extends FakeSpeechInput {
  @override
  Future<void> stop() async {
    stops++;
  }
}
