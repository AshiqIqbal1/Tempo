import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/voice_orb.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';
import 'package:tempo/src/widgets/wash.dart';

import '../assistant/support.dart';
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart' show FakeHandler, TestCovers, track;

List<AssistantEvent> _reply(String text) => [
  const StatusEvent(step: 'thinking', text: 'Thinking'),
  DeltaEvent(text),
  const DoneEvent(conversationId: 1, turns: 1),
];

/// A home screen with one button that opens voice mode, the way the chat page
/// does.
class _Opener extends StatelessWidget {
  const _Opener();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: ElevatedButton(
        key: const Key('open-voice'),
        onPressed: () => Navigator.of(
          context,
          rootNavigator: true,
        ).push(voicePageRoute(context)),
        child: const Text('voice'),
      ),
    ),
  );
}

VoiceOrb _orb(WidgetTester tester) =>
    tester.widget<VoiceOrb>(find.byType(VoiceOrb));

/// The words of the main line, whether it is a headline, a live transcript or
/// a reply.
String? _say(WidgetTester tester) {
  for (final key in ['voice-caption', 'voice-headline']) {
    final found = find.byKey(Key(key));
    if (found.evaluate().isEmpty) continue;
    final widget = tester.widget(found);
    if (widget is Text) {
      return widget.textSpan?.toPlainText(includePlaceholders: false) ??
          widget.data;
    }
  }
  return null;
}

String? _hint(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('voice-hint'))).data;

void main() {
  late AssistantUi ui;
  setUp(() => ui = AssistantUi());
  tearDown(() => ui.dispose());

  Future<void> openVoice(WidgetTester tester, {FakeHandler? handler}) async {
    await showAssistant(tester, ui, const _Opener(), handler: handler);
    await tester.tap(find.byKey(const Key('open-voice')));
    await settleUi(tester, rounds: 12);
  }

  String? orbLabel(WidgetTester tester) {
    final semantics = tester.getSemantics(find.byKey(const Key('voice-orb')));
    return semantics.label;
  }

  group('opening', () {
    testWidgets('it listens at once', (tester) async {
      final handle = tester.ensureSemantics();
      await openVoice(tester);
      expect(find.byType(VoicePage), findsOneWidget);
      expect(ui.input.listens, 1);
      expect(orbLabel(tester), 'Listening');
      handle.dispose();
    });

    testWidgets('the orb is the colour of the cover, as it is', (tester) async {
      // Too dark to read as text on the page, so the app's accent lightens
      // it. The orb is a picture and keeps the cover's own colour.
      final handler = FakeHandler()..nowPlaying(track(1, accent: '#1F3A93'));
      await openVoice(tester, handler: handler);
      expect(_orb(tester).accent, const Color(0xFF1F3A93));
    });

    testWidgets('with no cover colour the orb is the fallback orange', (
      tester,
    ) async {
      await openVoice(tester);
      expect(_orb(tester).accent, TempoTokens.colors.fallbackAccent);
    });

    testWidgets('it says to go ahead, with something to try', (tester) async {
      await openVoice(tester);
      expect(_say(tester), "Go ahead, I'm listening");
      expect(find.byKey(const Key('voice-sub')), findsOneWidget);
      expect(find.textContaining('Try:', findRichText: true), findsOneWidget);
    });

    testWidgets('music that was playing is paused, and the hint says so', (
      tester,
    ) async {
      ui.player.startWith([card(1).toTrack()]);
      await openVoice(tester);
      expect(ui.player.playing, isFalse);
      expect(_hint(tester), 'Music is paused while we talk.');
    });

    testWidgets('there is a handle at the top and no buttons', (tester) async {
      await openVoice(tester);
      expect(find.byKey(const Key('voice-handle')), findsOneWidget);
      expect(find.byKey(const Key('voice-close')), findsNothing);
      expect(find.byType(IconButton), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('behind the orb: the shallow wash and the board glow', (
      tester,
    ) async {
      await openVoice(tester);
      expect(find.byType(AccentWash), findsOneWidget);
      expect(find.byKey(const Key('voice-glow')), findsOneWidget);
    });
  });

  group('captions', () {
    testWidgets('what is heard shows while it is said, with a caret', (
      tester,
    ) async {
      await openVoice(tester);
      ui.input.partial('play some');
      await tester.pump();
      expect(_say(tester), 'play some');
      expect(find.byKey(const Key('voice-caret')), findsOneWidget);
      expect(_orb(tester).hearing, isTrue);
      expect(_hint(tester), isNotEmpty);
    });

    testWidgets('the reply shows as it is said', (tester) async {
      ui.backend.script = (_) => _reply('Here you go.');
      ui.client.autoFinish = false;
      await openVoice(tester);
      ui.input.say('hello there');
      await settleUi(tester);
      expect(_say(tester), 'Here you go.');
      expect(_orb(tester).phase, OrbPhase.speaking);
      expect(_hint(tester), 'Tap the orb to talk over me.');
    });

    testWidgets('the heard sentence and the reply are not stacked', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply('Here you go.');
      ui.client.autoFinish = false;
      await openVoice(tester);
      ui.input.say('hello there');
      await settleUi(tester);
      expect(
        find.textContaining('hello there', findRichText: true),
        findsNothing,
      );
    });

    testWidgets('while it thinks it says what it is doing', (tester) async {
      await openVoice(tester);
      ui.input.say('something calm');
      await settleUi(tester);
      ui.backend.last.emit(
        const StatusEvent(
          step: 'tool',
          tool: 'search_library',
          text: 'Searching your library',
        ),
      );
      await settleUi(tester);
      expect(_say(tester), 'Looking in your library');
      expect(
        find.textContaining('Searching your library', findRichText: true),
        findsOneWidget,
      );
      expect(find.byKey(const Key('voice-dots')), findsOneWidget);
      expect(_hint(tester), 'Tap the orb to cancel.');
    });

    testWidgets('with captions off there are no words under the orb', (
      tester,
    ) async {
      ui = AssistantUi(settings: const AssistantSettings(captions: false));
      ui.backend.script = (_) => _reply('Here you go.');
      await openVoice(tester);
      ui.input.partial('play some');
      await tester.pump();
      expect(find.byKey(const Key('voice-caption')), findsNothing);
      ui.input.say('play some music');
      await settleUi(tester);
      expect(find.text('Here you go.', findRichText: true), findsNothing);
      expect(ui.backend.requests, hasLength(1), reason: 'still heard and sent');
    });
  });

  group('what was heard', () {
    testWidgets('an unsure sentence is asked back, and yes sends it', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply('Ok.');
      await openVoice(tester);
      ui.input.say('play jass', confidence: 0.2);
      await settleUi(tester);
      expect(ui.backend.requests, isEmpty);
      expect(_say(tester), 'play jass');
      expect(
        find.textContaining('Say yes', findRichText: true),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(FilledButton), findsNothing);

      ui.input.say('yes');
      await settleUi(tester);
      expect(ui.backend.requests.single.message, 'play jass');
      expect(ui.backend.requests.single.voice, isTrue);
    });

    testWidgets('no throws it away and listens again', (tester) async {
      await openVoice(tester);
      ui.input.say('mumble', confidence: 0.2);
      await settleUi(tester);
      ui.input.say('no');
      await settleUi(tester);
      expect(ui.backend.requests, isEmpty);
      expect(_say(tester), "Go ahead, I'm listening");
    });
  });

  group('leaving', () {
    Future<void> expectLeft(WidgetTester tester) async {
      await settleUi(tester, rounds: 12);
      expect(find.byType(VoicePage), findsNothing);
      expect(ui.input.cancels, greaterThan(0));
      expect(ui.audio.ends, 1);
    }

    testWidgets('swiping down leaves', (tester) async {
      await openVoice(tester);
      await tester.fling(
        find.byKey(const Key('voice-page')),
        const Offset(0, 500),
        1500,
      );
      await expectLeft(tester);
    });

    testWidgets('the back button leaves', (tester) async {
      await openVoice(tester);
      await tester.binding.handlePopRoute();
      await expectLeft(tester);
    });

    testWidgets('a slow, short swipe does not leave: the page springs back', (
      tester,
    ) async {
      await openVoice(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('voice-page'))),
      );
      // The first move only gets past the touch slop.
      await gesture.moveBy(const Offset(0, 40));
      await gesture.moveBy(const Offset(0, 60));
      await tester.pump();
      final dragged = tester.getTopLeft(find.byType(VoicePage)).dy;
      expect(dragged, greaterThan(0), reason: 'the page follows the finger');
      await gesture.up();
      await settleUi(tester, rounds: 12);
      expect(find.byType(VoicePage), findsOneWidget);
      expect(tester.getTopLeft(find.byType(VoicePage)).dy, 0);
      expect(ui.audio.ends, 0);
    });

    testWidgets('a long swipe leaves, even when slow', (tester) async {
      await openVoice(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('voice-page'))),
      );
      await gesture.moveBy(const Offset(0, 300));
      await gesture.moveBy(const Offset(0, 300));
      await gesture.up();
      await expectLeft(tester);
    });

    testWidgets('a swipe leaves when the words are long', (tester) async {
      ui.backend.script = (_) => _reply(
        List.filled(40, 'This is a long answer that goes on.').join(' '),
      );
      ui.client.autoFinish = false;
      await openVoice(tester);
      ui.input.say('tell me everything');
      await settleUi(tester);
      await tester.fling(
        find.byKey(const Key('voice-say')),
        const Offset(0, 500),
        1500,
      );
      await expectLeft(tester);
    });

    testWidgets('sending the app to the background leaves', (tester) async {
      await openVoice(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      // Frames stop while the app is in the background; the pop is drawn
      // when it comes back.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await expectLeft(tester);
    });

    testWidgets('the music comes back when nothing new was started', (
      tester,
    ) async {
      ui.player.startWith([card(1).toTrack()]);
      await openVoice(tester);
      expect(ui.player.playing, isFalse);
      await tester.binding.handlePopRoute();
      await settleUi(tester, rounds: 12);
      expect(ui.player.playing, isTrue);
    });

    testWidgets('a page that closes itself after starting music does not '
        'restore the old one', (tester) async {
      ui.player.startWith([card(50).toTrack()]);
      ui.backend.script = (_) => [
        PlayAction('a1', tracks: [card(1)]),
        const DeltaEvent('Playing it.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      await openVoice(tester);
      ui.input.say('play something');
      await settleUi(tester, rounds: 30);
      expect(find.byType(VoicePage), findsNothing);
      expect(ui.player.queue.map((t) => t.id), [1]);
      expect(ui.player.playing, isTrue);
    });
  });

  group('a command the server reads', () {
    const timings = VoiceTimings(
      silence: Duration(seconds: 30),
      afterMusic: Duration(milliseconds: 600),
    );

    testWidgets('says what it picked, and that Undo is in the chat', (
      tester,
    ) async {
      ui.timings = timings;
      ui.player.startWith([card(50).toTrack()]);
      ui.backend.resolver = (_) => songResolution();
      await openVoice(tester);
      ui.input.say('play munbe vaa');
      await settleUi(tester);

      expect(
        find.byType(VoicePage),
        findsOneWidget,
        reason: 'it says so first',
      );
      expect(_say(tester), 'Playing Munbe Vaa by A. R. Rahman.');
      expect(
        find.textContaining('Undo is in the chat', findRichText: true),
        findsOneWidget,
      );
      expect(find.byKey(const Key('voice-undo')), findsNothing);
      expect(ui.client.spoken, ['Playing Munbe Vaa by A. R. Rahman.']);
      expect(ui.player.queue.map((t) => t.id), [7]);
      expect(_orb(tester).phase, OrbPhase.speaking);
    });

    testWidgets('left alone, the page closes by itself', (tester) async {
      ui.timings = timings;
      ui.backend.resolver = (_) => songResolution();
      await openVoice(tester);
      ui.input.say('play munbe vaa');
      await settleUi(tester);
      expect(find.byType(VoicePage), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await settleUi(tester, rounds: 12);
      expect(find.byType(VoicePage), findsNothing);
      expect(ui.player.queue.map((t) => t.id), [7]);
    });

    testWidgets('a slow assistant is said, and shown as a failure', (
      tester,
    ) async {
      await openVoice(tester);
      ui.input.say('something to relax to');
      await tester.pump(const Duration(seconds: 11));
      await settleUi(tester);

      const message =
          'The assistant is taking too long. Try again, or ask for a song by name.';
      expect(ui.client.spoken, [message]);
      expect(_say(tester), "Couldn't reach the model");
      expect(
        find.textContaining('Your music is fine', findRichText: true),
        findsOneWidget,
      );
      expect(_hint(tester), 'Or swipe down to go back to the chat.');
    });
  });

  group('a song the assistant started', () {
    testWidgets('shows its cover and name as Up first', (tester) async {
      await tester.runAsync(TestCovers.prepare);
      ui.client.autoFinish = false;
      ui.backend.script = (_) => [
        PlayAction('a1', tracks: [card(1)]),
        const DeltaEvent('Found a song. Starting with it.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      await openVoice(tester);
      ui.input.say('play something');
      await settleUi(tester);
      expect(find.byKey(const Key('voice-up-first')), findsOneWidget);
      expect(
        find.textContaining('Up first:', findRichText: true),
        findsOneWidget,
      );
    });
  });

  group('the orb', () {
    testWidgets('a tap while it speaks stops the voice', (tester) async {
      ui.client.autoFinish = false;
      ui.backend.script = (_) => _reply('One. Two. Three.');
      await openVoice(tester);
      ui.input.say('talk');
      await settleUi(tester);
      expect(ui.client.speaking, isTrue);
      final stops = ui.client.stops;
      await tester.tap(find.byKey(const Key('voice-orb')));
      await settleUi(tester);
      expect(ui.client.stops, greaterThan(stops));
      expect(ui.input.listens, 2, reason: 'listens again after talking over');
    });

    testWidgets('with Remove animations on it is still, and its look tells '
        'the state', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      ui.backend.script = (_) => _reply('Ok.');
      ui.client.autoFinish = false;
      await openVoice(tester);
      expect(_orb(tester).phase, OrbPhase.listening);
      expect(tester.hasRunningAnimations, isFalse);
      ui.input.say('hello');
      await settleUi(tester);
      expect(ui.client.speaking, isTrue);
      expect(_orb(tester).phase, OrbPhase.speaking);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('eight seconds of silence pauses it, and says how to wake it', (
      tester,
    ) async {
      ui.timings = const VoiceTimings(
        silence: Duration(milliseconds: 300),
        afterMusic: Duration(milliseconds: 100),
      );
      await openVoice(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await settleUi(tester);
      expect(_orb(tester).phase, OrbPhase.paused);
      expect(_orb(tester).micOff, isFalse);
      expect(_say(tester), 'Paused');
      expect(
        find.textContaining(
          'Tap the orb when you want to talk',
          findRichText: true,
        ),
        findsOneWidget,
      );
    });
  });

  group('when it cannot listen', () {
    testWidgets('a refused microphone is a dim orb with Open settings', (
      tester,
    ) async {
      ui.micPort
        ..current = MicStatus.denied
        ..answer = MicStatus.denied;
      final handle = tester.ensureSemantics();
      await openVoice(tester);
      expect(orbLabel(tester), 'Paused');
      expect(_orb(tester).micOff, isTrue);
      expect(_say(tester), 'Microphone is off');
      expect(
        find.textContaining('Allow it in Android settings', findRichText: true),
        findsOneWidget,
      );
      expect(_hint(tester), 'Or swipe down to go back to the chat.');
      expect(find.byType(FilledButton), findsOneWidget);
      await tester.tap(find.byKey(const Key('voice-open-settings')));
      await settleUi(tester);
      expect(ui.micPort.settingsOpened, 1);
      expect(ui.micPort.requests, 1);
      handle.dispose();
    });

    testWidgets('a phone with no recognizer says so, with no button', (
      tester,
    ) async {
      ui.input.canInitialize = false;
      await openVoice(tester);
      expect(_say(tester), 'Speech recognition is off');
      expect(_orb(tester).micOff, isTrue);
      expect(find.byKey(const Key('voice-open-settings')), findsNothing);
    });

    testWidgets('a failed turn is a dim orb that says the music is fine', (
      tester,
    ) async {
      ui.backend.script = (_) => const [
        ErrorEvent(code: 'internal_error', message: 'Something broke.'),
      ];
      await openVoice(tester);
      ui.input.say('hello');
      await settleUi(tester);
      expect(_say(tester), "Couldn't reach the model");
      expect(_orb(tester).micOff, isTrue);
      expect(
        find.textContaining(
          'Your music is fine. Tap the orb to try again.',
          findRichText: true,
        ),
        findsOneWidget,
      );
    });
  });

  group('the hint at the bottom', () {
    testWidgets('is the lighter grey, 13 sp, 56 high at least', (tester) async {
      await openVoice(tester);
      final text = tester.widget<Text>(find.byKey(const Key('voice-hint')));
      expect(text.style!.color, TempoTokens.colors.textSecondary);
      expect(text.style!.fontSize, 13);
      final box = tester.getSize(
        find
            .ancestor(
              of: find.byKey(const Key('voice-hint')),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(box.height, greaterThanOrEqualTo(56));
    });
  });
}
