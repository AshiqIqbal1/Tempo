import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/views/assistant/voice_settings.dart';
import 'package:tempo/src/views/settings.dart';

import '../assistant/support.dart' show offStatus;
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart';

const _group = Key('settings-group-Assistant');

const _soft = SpeechVoice(name: 'en-us-x-iom-local', locale: 'en-US');
const _deep = SpeechVoice(name: 'en-gb-x-rjs-local', locale: 'en-GB');

void main() {
  setUpAll(loadBundledFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late AssistantUi ui;
  setUp(() => ui = AssistantUi());
  tearDown(() => ui.dispose());

  Future<void> openSettings(WidgetTester tester) async {
    await showAssistant(tester, ui, const SettingsView());
    await tester.pump(const Duration(milliseconds: 100));
  }

  group('the Assistant group', () {
    testWidgets('shows with a Voice field and two switches', (tester) async {
      await openSettings(tester);
      expect(find.byKey(_group), findsOneWidget);
      expect(find.byKey(const Key('settings-row-voice')), findsOneWidget);
      expect(find.text('Phone default'), findsOneWidget);
      expect(find.byKey(const Key('settings-switch-spoken')), findsOneWidget);
      expect(find.byKey(const Key('settings-switch-captions')), findsOneWidget);
    });

    testWidgets('is not there when the assistant is off on the server', (
      tester,
    ) async {
      ui.backend.statusResult = offStatus;
      ui.storage.writeAvailable(AssistantUi.scope, false);
      await openSettings(tester);
      expect(find.byKey(_group), findsNothing);
    });

    testWidgets('the switches start from what was saved and save a change', (
      tester,
    ) async {
      ui = AssistantUi(
        settings: const AssistantSettings(spokenReplies: false, captions: true),
      );
      await openSettings(tester);
      Switch sw(String key) => tester.widget<Switch>(find.byKey(Key(key)));
      expect(sw('settings-switch-spoken').value, isFalse);
      expect(sw('settings-switch-captions').value, isTrue);
      await tester.tap(find.byKey(const Key('settings-switch-spoken')));
      await tester.tap(find.byKey(const Key('settings-switch-captions')));
      await tester.pump();
      final saved = ui.storage.readSettings();
      expect(saved.spokenReplies, isTrue);
      expect(saved.captions, isFalse);
    });

    testWidgets('tapping the row also flips the switch', (tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('settings-row-spoken')));
      await tester.pump();
      expect(ui.storage.readSettings().spokenReplies, isFalse);
    });

    testWidgets('the Voice field shows the chosen voice', (tester) async {
      ui = AssistantUi(
        settings: const AssistantSettings(
          voiceName: 'en-gb-x-rjs-local',
          voiceLocale: 'en-GB',
        ),
      );
      await openSettings(tester);
      expect(find.text('en-gb-x-rjs-local'), findsOneWidget);
      expect(find.text('Phone default'), findsNothing);
    });
  });

  group('the voice page', () {
    Future<void> openVoices(WidgetTester tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('settings-row-voice')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('lists the phone default and every voice of the phone', (
      tester,
    ) async {
      ui.client.available = [_soft, _deep];
      await openVoices(tester);
      expect(find.byType(VoiceSettingsPage), findsOneWidget);
      expect(find.byKey(const Key('voice-option-default')), findsOneWidget);
      expect(find.byKey(Key('voice-option-${_soft.name}')), findsOneWidget);
      expect(find.byKey(Key('voice-option-${_deep.name}')), findsOneWidget);
    });

    testWidgets('choosing a voice keeps it and gives it to the speaker', (
      tester,
    ) async {
      ui.client.available = [_soft, _deep];
      await openVoices(tester);
      await tester.tap(find.byKey(Key('voice-option-${_deep.name}')));
      await tester.pump();
      expect(ui.storage.readSettings().voiceName, _deep.name);
      expect(ui.storage.readSettings().voiceLocale, _deep.locale);
      expect(ui.client.chosen, _deep);
    });

    testWidgets('the phone default can be chosen again', (tester) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _soft.name,
          voiceLocale: _soft.locale,
        ),
      );
      ui.client.available = [_soft];
      await openVoices(tester);
      await tester.tap(find.byKey(const Key('voice-option-default')));
      await tester.pump();
      expect(ui.storage.readSettings().voiceName, isNull);
      expect(ui.client.chosen, isNull);
    });

    testWidgets('Play sample says a sample in the chosen voice', (
      tester,
    ) async {
      ui.client.available = [_soft, _deep];
      await openVoices(tester);
      await tester.tap(find.byKey(Key('voice-option-${_soft.name}')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('voice-play-sample')));
      await tester.pump(const Duration(milliseconds: 10));
      expect(ui.client.spoken, [voiceSampleText]);
      expect(ui.client.chosen, _soft);
    });

    testWidgets('a phone with no voices says so and still plays a sample', (
      tester,
    ) async {
      await openVoices(tester);
      expect(find.byKey(const Key('voice-none')), findsOneWidget);
      await tester.tap(find.byKey(const Key('voice-play-sample')));
      await tester.pump(const Duration(milliseconds: 10));
      expect(ui.client.spoken, [voiceSampleText]);
    });

    testWidgets('a sample that cannot be said does not crash the page', (
      tester,
    ) async {
      ui.client.failNext = true;
      await openVoices(tester);
      await tester.tap(find.byKey(const Key('voice-play-sample')));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text("Couldn't play the sample"), findsOneWidget);
    });
  });
}
