import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/views/assistant/voice_orb.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';

import '../assistant/ui_support.dart';

/// A home screen with one button that opens voice mode.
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

String? _headline(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('voice-headline'))).data;

String? _hint(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('voice-hint'))).data;

void main() {
  late AssistantUi ui;
  setUp(() {
    ui = AssistantUi();
    ui.wake.supported = true;
  });
  tearDown(() => ui.dispose());

  Future<void> openVoice(WidgetTester tester) async {
    await showAssistant(tester, ui, const _Opener());
    await tester.tap(find.byKey(const Key('open-voice')));
    await settleUi(tester, rounds: 12);
  }

  testWidgets('it opens waiting, with a calm hint and the microphone with '
      'the detector', (tester) async {
    final handle = tester.ensureSemantics();
    await openVoice(tester);
    expect(find.byType(VoicePage), findsOneWidget);
    expect(_headline(tester), 'Say "Hey Tempo"');
    expect(_hint(tester), contains('Hey Tempo'));
    expect(ui.input.listens, 0);
    expect(ui.wake.armed, isTrue);
    expect(
      tester.getSemantics(find.byKey(const Key('voice-orb'))).label,
      'Waiting for Hey Tempo',
    );
    handle.dispose();
  });

  testWidgets('saying hey Tempo wakes the orb and listens', (tester) async {
    final handle = tester.ensureSemantics();
    await openVoice(tester);
    ui.wake.hear();
    await settleUi(tester, rounds: 6);
    expect(ui.cue.plays, 1);
    expect(ui.input.listening, isTrue);
    expect(
      tester.getSemantics(find.byKey(const Key('voice-orb'))).label,
      'Listening',
    );
    expect(find.text("Go ahead, I'm listening"), findsOneWidget);
    handle.dispose();
  });

  testWidgets('tapping the orb still talks', (tester) async {
    await openVoice(tester);
    await tester.tap(find.byType(VoiceOrb));
    await settleUi(tester, rounds: 6);
    expect(ui.input.listening, isTrue);
    expect(ui.wake.armed, isFalse);
    expect(ui.cue.plays, 0);
  });

  testWidgets('a detector that cannot load says so and still taps', (
    tester,
  ) async {
    ui.wake.canLoad = false;
    await openVoice(tester);
    expect(_headline(tester), 'Tap the orb to talk');
    expect(find.byKey(const Key('voice-sub')), findsOneWidget);
    await tester.tap(find.byType(VoiceOrb));
    await settleUi(tester, rounds: 6);
    expect(ui.input.listening, isTrue);
  });

  testWidgets('sending the app to the background leaves and lets the '
      'microphone go', (tester) async {
    await openVoice(tester);
    expect(ui.wake.armed, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settleUi(tester, rounds: 12);
    expect(find.byType(VoicePage), findsNothing);
    expect(ui.wake.armed, isFalse);
    expect(ui.wake.disposes, 1);
    expect(ui.input.listening, isFalse);
    expect(ui.audio.ends, 1);
    ui.wake.hear();
    await settleUi(tester, rounds: 4);
    expect(ui.input.listens, 0, reason: 'nothing wakes a page that is gone');
  });

  testWidgets('swiping down to leave lets the microphone go', (tester) async {
    await openVoice(tester);
    await tester.fling(
      find.byKey(const Key('voice-page')),
      const Offset(0, 500),
      1500,
    );
    await settleUi(tester, rounds: 12);
    expect(find.byType(VoicePage), findsNothing);
    expect(ui.wake.armed, isFalse);
    expect(ui.wake.disposes, 1);
  });
}
