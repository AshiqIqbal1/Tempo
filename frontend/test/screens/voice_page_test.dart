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

import '../assistant/support.dart';
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart' show FakeHandler, track;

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

Color _orbColour(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(
      of: find.byKey(const Key('voice-orb-core')),
      matching: find.byType(DecoratedBox),
    ),
  );
  return ((box.decoration as BoxDecoration).gradient! as RadialGradient)
      .colors
      .first;
}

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

    testWidgets('the orb takes its colour from the cover accent', (
      tester,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(1, accent: '#3FD6D3'));
      await openVoice(tester, handler: handler);
      final accent = tester.element(find.byKey(const Key('voice-orb'))).accent;
      expect(accent.isFallback, isFalse);
      expect(_orbColour(tester), orbColor(OrbPhase.listening, accent.color));
    });

    testWidgets('music that was playing is paused, and the page says so', (
      tester,
    ) async {
      ui.player.startWith([card(1).toTrack()]);
      await openVoice(tester);
      expect(ui.player.playing, isFalse);
      expect(find.text('Music paused while listening'), findsOneWidget);
    });
  });

  group('captions', () {
    testWidgets('what is heard shows while it is said', (tester) async {
      await openVoice(tester);
      ui.input.partial('play some');
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const Key('voice-caption')),
          matching: find.text('play some'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the reply shows as it is written', (tester) async {
      ui.backend.script = (_) => _reply('Here you go.');
      await openVoice(tester);
      ui.input.say('hello there');
      await settleUi(tester);
      expect(find.text('Here you go.'), findsOneWidget);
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
      expect(find.text('Here you go.'), findsNothing);
      expect(ui.backend.requests, hasLength(1), reason: 'still heard and sent');
    });
  });

  group('what was heard', () {
    testWidgets(
      'an unsure sentence is an editable line and Send sends the fix',
      (tester) async {
        ui.backend.script = (_) => _reply('Ok.');
        await openVoice(tester);
        ui.input.say('play jass', confidence: 0.2);
        await settleUi(tester);
        expect(ui.backend.requests, isEmpty);
        final field = find.byKey(const Key('voice-pending-field'));
        expect(tester.widget<TextField>(field).controller!.text, 'play jass');
        await tester.enterText(field, 'play jazz');
        await tester.tap(find.byKey(const Key('voice-pending-send')));
        await settleUi(tester);
        expect(ui.backend.requests.single.message, 'play jazz');
        expect(ui.backend.requests.single.voice, isTrue);
        expect(find.byKey(const Key('voice-pending-field')), findsNothing);
      },
    );

    testWidgets('Discard throws it away and listens again', (tester) async {
      await openVoice(tester);
      ui.input.say('mumble', confidence: 0.2);
      await settleUi(tester);
      await tester.tap(find.byKey(const Key('voice-pending-discard')));
      await settleUi(tester);
      expect(ui.backend.requests, isEmpty);
      expect(ui.input.listens, 2);
      expect(find.byKey(const Key('voice-pending-field')), findsNothing);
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

    testWidgets('the Close button leaves', (tester) async {
      await openVoice(tester);
      await tester.tap(find.byKey(const Key('voice-close')));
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
      await tester.tap(find.byKey(const Key('voice-close')));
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
      afterMusic: Duration(milliseconds: 100),
      afterCommand: Duration(seconds: 2),
    );

    testWidgets('shows what was heard and picked, with an Undo that works', (
      tester,
    ) async {
      ui.timings = timings;
      ui.player.startWith([card(50).toTrack()]);
      ui.backend.resolver = (_) => songResolution();
      await openVoice(tester);
      ui.input.say('play munbe vaa');
      await settleUi(tester);

      expect(find.byType(VoicePage), findsOneWidget, reason: 'time to undo');
      expect(find.text('play munbe vaa'), findsOneWidget);
      expect(find.text('Playing Munbe Vaa by A. R. Rahman.'), findsOneWidget);
      expect(ui.client.spoken, ['Playing Munbe Vaa by A. R. Rahman.']);
      expect(ui.player.queue.map((t) => t.id), [7]);

      await tester.tap(find.byKey(const Key('voice-undo')));
      await settleUi(tester);

      expect(ui.player.queue.map((t) => t.id), [50]);
      expect(find.byKey(const Key('voice-undo')), findsNothing);
      expect(find.text('Undone.'), findsOneWidget);
      expect(find.byType(VoicePage), findsOneWidget);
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

    testWidgets('an Undo shows even with captions off', (tester) async {
      ui.storage.writeSettings(const AssistantSettings(captions: false));
      ui.timings = timings;
      ui.backend.resolver = (_) => songResolution();
      await openVoice(tester);
      ui.input.say('play munbe vaa');
      await settleUi(tester);

      expect(find.byKey(const Key('voice-caption')), findsNothing);
      expect(find.byKey(const Key('voice-undo')), findsOneWidget);
    });

    testWidgets('a slow assistant is said under the orb', (tester) async {
      await openVoice(tester);
      ui.input.say('something to relax to');
      await tester.pump(const Duration(seconds: 11));
      await settleUi(tester);

      const message =
          'The assistant is taking too long. Try again, or ask for a song by name.';
      expect(find.text(message), findsOneWidget);
      expect(ui.client.spoken, [message]);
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

    testWidgets('with Remove animations on it is still and the colour tells '
        'the state', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      ui.backend.script = (_) => _reply('Ok.');
      ui.client.autoFinish = false;
      await openVoice(tester);
      final listening = _orbColour(tester);
      expect(tester.hasRunningAnimations, isFalse);
      ui.input.say('hello');
      await settleUi(tester);
      expect(ui.client.speaking, isTrue);
      final speaking = _orbColour(tester);
      expect(speaking, isNot(listening));
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  group('when it cannot listen', () {
    testWidgets('a refused microphone is a grey orb with Open settings', (
      tester,
    ) async {
      ui.micPort
        ..current = MicStatus.denied
        ..answer = MicStatus.denied;
      final handle = tester.ensureSemantics();
      await openVoice(tester);
      expect(orbLabel(tester), 'Paused');
      expect(find.text('Microphone is off'), findsOneWidget);
      await tester.tap(find.byKey(const Key('voice-open-settings')));
      await settleUi(tester);
      expect(ui.micPort.settingsOpened, 1);
      expect(ui.micPort.requests, 1);
      handle.dispose();
    });

    testWidgets('a failed turn is said under the orb', (tester) async {
      ui.backend.script = (_) => const [
        ErrorEvent(code: 'internal_error', message: 'Something broke.'),
      ];
      await openVoice(tester);
      ui.input.say('hello');
      await settleUi(tester);
      expect(find.text('Something broke.'), findsOneWidget);
    });
  });
}
