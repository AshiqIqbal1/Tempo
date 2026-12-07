import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/assistant/call_providers.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/calls/contacts_port.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_settings.dart';
import 'package:tempo/src/views/settings.dart';

import '../assistant/support.dart' show offStatus;
import '../assistant/ui_support.dart';
import '../calls/fake_calls.dart';
import '../support/screen_harness.dart';

const _group = Key('settings-group-Assistant');
const _row = Key('settings-row-assistant');

// Two voices of one locale and one of another, as a phone lists them.
const _soft = SpeechVoice(
  name: 'en-us-x-iom-local',
  locale: 'en-US',
  quality: 'high',
  networkRequired: false,
);
const _clear = SpeechVoice(
  name: 'en-us-x-tpd-network',
  locale: 'en-US',
  quality: 'normal',
  networkRequired: true,
);
const _deep = SpeechVoice(
  name: 'en-gb-x-rjs-local',
  locale: 'en-GB',
  quality: 'very high',
  networkRequired: false,
);

Finder _key(String key) => find.byKey(Key(key));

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

  Future<void> openPage(WidgetTester tester) async {
    await showAssistant(tester, ui, const AssistantSettingsPage());
  }

  /// Opens the Voice field and lets its list unfold.
  Future<void> openField(WidgetTester tester) async {
    await tester.tap(_key('voice-field'));
    await settleUi(tester);
  }

  group('Settings, the Assistant group', () {
    testWidgets('has one Assistant row and none of the old ones', (
      tester,
    ) async {
      await openSettings(tester);
      expect(find.byKey(_group), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(_group), matching: find.byType(InkWell)),
        findsOneWidget,
      );
      expect(find.byKey(_row), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(_row), matching: find.text('Assistant')),
        findsOneWidget,
      );
      expect(find.text('Voice, spoken replies and captions'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(_row),
          matching: find.byIcon(Icons.auto_awesome_outlined),
        ),
        findsOneWidget,
      );
      for (final gone in [
        'settings-row-voice',
        'settings-row-spoken',
        'settings-row-captions',
        'settings-switch-spoken',
        'settings-switch-captions',
      ]) {
        expect(_key(gone), findsNothing, reason: gone);
      }
    });

    testWidgets(
      'is one read-only row when the assistant is off on the server',
      (tester) async {
        ui.backend.statusResult = offStatus;
        ui.storage.writeAvailable(AssistantUi.scope, false);
        await openSettings(tester);
        expect(find.byKey(_group), findsOneWidget);
      },
    );

    testWidgets('the row opens the Assistant page', (tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(_row));
      await settleUi(tester, rounds: 12);
      expect(find.byType(AssistantSettingsPage), findsOneWidget);
      expect(_key('voice-field'), findsOneWidget);
    });

    testWidgets('the page goes back to Settings', (tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(_row));
      await settleUi(tester, rounds: 12);
      await tester.tap(find.byTooltip('Back'));
      await settleUi(tester, rounds: 12);
      expect(find.byType(AssistantSettingsPage), findsNothing);
      expect(find.byKey(_group), findsOneWidget);
    });
  });

  group('the Voice field', () {
    testWidgets('has the page title and a VOICE label', (tester) async {
      await openPage(tester);
      expect(find.text('Assistant'), findsOneWidget);
      expect(find.text('VOICE'), findsOneWidget);
    });

    testWidgets('shows Phone default to begin with', (tester) async {
      await openPage(tester);
      final field = find.byKey(const Key('voice-field'));
      expect(
        find.descendant(of: field, matching: find.text('Phone default')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: field,
          matching: find.text('Whatever voice your phone uses'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('is a tall tappable box with a chevron', (tester) async {
      await openPage(tester);
      final size = tester.getSize(_key('voice-field'));
      expect(size.height, greaterThanOrEqualTo(52));
      expect(
        find.descendant(
          of: _key('voice-field'),
          matching: find.byIcon(Icons.expand_more_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows the friendly name of the chosen voice', (tester) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _deep.name,
          voiceLocale: _deep.locale,
        ),
      );
      ui.client.available = [_soft, _clear, _deep];
      await openPage(tester);
      final field = _key('voice-field');
      expect(
        find.descendant(
          of: field,
          matching: find.text('English (UK), voice 1'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: field, matching: find.text('higher quality')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: field, matching: find.text('Phone default')),
        findsNothing,
      );
    });

    testWidgets('counts the voices of a locale in list order', (tester) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _clear.name,
          voiceLocale: _clear.locale,
        ),
      );
      ui.client.available = [_soft, _clear, _deep];
      await openPage(tester);
      expect(
        find.descendant(
          of: _key('voice-field'),
          matching: find.text('English (US), voice 2'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('does not crash on a saved voice that is not installed', (
      tester,
    ) async {
      ui = AssistantUi(
        settings: const AssistantSettings(
          voiceName: 'en-au-x-gone-local',
          voiceLocale: 'en-AU',
        ),
      );
      ui.client.available = [_soft];
      await openPage(tester);
      expect(tester.takeException(), isNull);
      expect(
        find.descendant(
          of: _key('voice-field'),
          matching: find.text('en-au-x-gone-local'),
        ),
        findsOneWidget,
      );
      // No row is the current one, and the field still opens.
      await openField(tester);
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
    });
  });

  group('the voice list', () {
    testWidgets('is closed until the field is tapped', (tester) async {
      ui.client.available = [_soft];
      await openPage(tester);
      expect(_key('voice-option-default'), findsNothing);
      expect(_key('voice-more'), findsNothing);
    });

    testWidgets('lists Phone default and every voice with friendly names', (
      tester,
    ) async {
      ui.client.available = [_soft, _clear, _deep];
      await openPage(tester);
      await openField(tester);

      expect(_key('voice-option-default'), findsOneWidget);
      for (final voice in [_soft, _clear, _deep]) {
        expect(_key('voice-option-${voice.name}'), findsOneWidget);
      }
      Finder inRow(String key, String text) =>
          find.descendant(of: _key(key), matching: find.text(text));
      expect(inRow('voice-option-default', 'Phone default'), findsOneWidget);
      expect(
        inRow('voice-option-default', 'Whatever voice your phone uses'),
        findsOneWidget,
      );
      expect(
        inRow('voice-option-${_soft.name}', 'English (US), voice 1'),
        findsOneWidget,
      );
      expect(
        inRow('voice-option-${_soft.name}', 'higher quality'),
        findsOneWidget,
      );
      expect(
        inRow('voice-option-${_clear.name}', 'English (US), voice 2'),
        findsOneWidget,
      );
      expect(inRow('voice-option-${_clear.name}', 'standard'), findsOneWidget);
      expect(
        inRow('voice-option-${_deep.name}', 'English (UK), voice 1'),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _key('voice-field'),
          matching: find.byIcon(Icons.expand_less_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('ends with where to find more voices', (tester) async {
      ui.client.available = [_soft];
      await openPage(tester);
      await openField(tester);
      expect(
        find.descendant(
          of: _key('voice-more'),
          matching: find.text('More voices: Android settings, Text-to-speech'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('marks the current row and gives the others a preview', (
      tester,
    ) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _clear.name,
          voiceLocale: _clear.locale,
        ),
      );
      ui.client.available = [_soft, _clear, _deep];
      await openPage(tester);
      await openField(tester);

      Finder checkIn(String key) => find.descendant(
        of: _key(key),
        matching: find.byIcon(Icons.check_rounded),
      );
      Finder previewIn(String key) => find.descendant(
        of: _key(key),
        matching: find.byIcon(Icons.play_circle_outline_rounded),
      );
      expect(checkIn('voice-option-${_clear.name}'), findsOneWidget);
      expect(_key('voice-preview-${_clear.name}'), findsNothing);
      for (final other in [_soft, _deep]) {
        expect(checkIn('voice-option-${other.name}'), findsNothing);
        expect(previewIn('voice-option-${other.name}'), findsOneWidget);
        expect(_key('voice-preview-${other.name}'), findsOneWidget);
        expect(find.byTooltip('Play a sample'), findsWidgets);
      }
      // Phone default is not the current one now.
      expect(checkIn('voice-option-default'), findsNothing);
      expect(_key('voice-preview-default'), findsOneWidget);

      // The check is the accent, and the row is washed with it.
      final accent = tester
          .element(_key('voice-option-${_clear.name}'))
          .accent
          .color;
      final icon = tester.widget<Icon>(checkIn('voice-option-${_clear.name}'));
      expect(icon.color, accent);
      final tint = tester
          .widget<Material>(_key('voice-option-${_clear.name}'))
          .color!;
      expect(tint.a, closeTo(0.14, 0.005));
      expect(tint.toARGB32() & 0xFFFFFF, accent.toARGB32() & 0xFFFFFF);
      final plain = tester.widget<Material>(_key('voice-option-${_soft.name}'));
      expect(plain.color, isNull, reason: 'the others are not tinted');
    });

    testWidgets('marks Phone default when it is the current one', (
      tester,
    ) async {
      ui.client.available = [_soft];
      await openPage(tester);
      await openField(tester);
      expect(
        find.descendant(
          of: _key('voice-option-default'),
          matching: find.byIcon(Icons.check_rounded),
        ),
        findsOneWidget,
      );
      expect(_key('voice-preview-default'), findsNothing);
      expect(_key('voice-preview-${_soft.name}'), findsOneWidget);
    });

    testWidgets(
      'choosing a voice keeps it, gives it to the speaker and closes',
      (tester) async {
        ui.client.available = [_soft, _deep];
        await openPage(tester);
        await openField(tester);
        await tester.tap(_key('voice-option-${_deep.name}'));
        await settleUi(tester);
        final saved = ui.storage.readSettings();
        expect(saved.voiceName, _deep.name);
        expect(saved.voiceLocale, _deep.locale);
        expect(ui.client.chosen, _deep);
        expect(_key('voice-option-default'), findsNothing, reason: 'closed');
        expect(
          find.descendant(
            of: _key('voice-field'),
            matching: find.text('English (UK), voice 1'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('the phone default can be chosen again', (tester) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _soft.name,
          voiceLocale: _soft.locale,
        ),
      );
      ui.client.available = [_soft];
      await openPage(tester);
      await openField(tester);
      await tester.tap(_key('voice-option-default'));
      await settleUi(tester);
      expect(ui.storage.readSettings().voiceName, isNull);
      expect(ui.storage.readSettings().voiceLocale, isNull);
      expect(ui.client.chosen, isNull);
      expect(
        find.descendant(
          of: _key('voice-field'),
          matching: find.text('Phone default'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('tapping the field again closes the list', (tester) async {
      ui.client.available = [_soft];
      await openPage(tester);
      await openField(tester);
      await openField(tester);
      expect(_key('voice-option-default'), findsNothing);
      expect(_key('voice-more'), findsNothing);
    });

    testWidgets('a phone with no voices says so', (tester) async {
      await openPage(tester);
      await openField(tester);
      expect(_key('voice-option-default'), findsOneWidget);
      expect(_key('voice-none'), findsOneWidget);
      expect(find.text('No other voices found'), findsOneWidget);
    });

    testWidgets('says it is looking while the voices load', (tester) async {
      final never = Completer<List<SpeechVoice>>();
      setPhone(tester);
      await tester.pumpWidget(
        host(
          const AssistantSettingsPage(),
          overrides: [
            ...ui.overrides,
            deviceVoicesProvider.overrideWith((ref) => never.future),
          ],
        ),
      );
      await settleUi(tester);
      await openField(tester);
      expect(_key('voice-loading'), findsOneWidget);
      expect(find.text('Looking for voices'), findsOneWidget);
      expect(_key('voice-option-default'), findsOneWidget);
    });

    testWidgets('says so when the phone cannot list them', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        host(
          const AssistantSettingsPage(),
          overrides: [
            ...ui.overrides,
            deviceVoicesProvider.overrideWith(
              (ref) => Future<List<SpeechVoice>>.error(StateError('no tts')),
            ),
          ],
        ),
      );
      await settleUi(tester);
      await openField(tester);
      expect(tester.takeException(), isNull);
      expect(_key('voice-none'), findsOneWidget);
      expect(find.text("Couldn't list the voices"), findsOneWidget);
    });
  });

  group('Play sample', () {
    testWidgets('is a Play sample chip with a play icon', (tester) async {
      await openPage(tester);
      expect(
        find.descendant(
          of: _key('voice-play-sample'),
          matching: find.text('Play sample'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _key('voice-play-sample'),
          matching: find.byIcon(Icons.play_arrow_rounded),
        ),
        findsOneWidget,
      );
      expect(
        tester.getSize(_key('voice-play-sample')).height,
        lessThanOrEqualTo(48),
      );
    });

    testWidgets('says a sample in the chosen voice', (tester) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _soft.name,
          voiceLocale: _soft.locale,
        ),
      );
      ui.client.available = [_soft, _deep];
      await openPage(tester);
      await tester.tap(_key('voice-play-sample'));
      await tester.pump(const Duration(milliseconds: 10));
      expect(ui.client.spoken, [voiceSampleText]);
      expect(ui.client.chosen, _soft);
    });

    testWidgets('the sample is the sample sentence', (tester) async {
      expect(
        voiceSampleText,
        "Hi, I'm your Tempo assistant. This is how I sound.",
      );
    });

    testWidgets('still plays on a phone with no voices', (tester) async {
      await openPage(tester);
      await tester.tap(_key('voice-play-sample'));
      await tester.pump(const Duration(milliseconds: 10));
      expect(ui.client.spoken, [voiceSampleText]);
    });

    testWidgets('a sample that cannot be said does not crash the page', (
      tester,
    ) async {
      ui.client.failNext = true;
      await openPage(tester);
      await tester.tap(_key('voice-play-sample'));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      final problem = find.text("Couldn't play the sample");
      expect(problem, findsOneWidget);
      expect(
        tester.widget<Text>(problem).style!.color,
        TempoTokens.colors.danger,
      );
    });

    testWidgets('the failure goes away on the next try', (tester) async {
      ui.client.failNext = true;
      await openPage(tester);
      await tester.tap(_key('voice-play-sample'));
      await tester.pump();
      await tester.pump();
      await tester.tap(_key('voice-play-sample'));
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.text("Couldn't play the sample"), findsNothing);
    });
  });

  group('a preview', () {
    testWidgets('speaks in that voice without choosing it', (tester) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _soft.name,
          voiceLocale: _soft.locale,
        ),
      );
      ui.client
        ..available = [_soft, _deep]
        ..autoFinish = false;
      await openPage(tester);
      await openField(tester);
      await tester.tap(_key('voice-preview-${_deep.name}'));
      await tester.pump(const Duration(milliseconds: 10));

      expect(ui.client.spoken, [voiceSampleText]);
      expect(ui.client.chosen, _deep, reason: 'it speaks in the previewed one');
      expect(ui.storage.readSettings().voiceName, _soft.name);
      expect(
        _key('voice-option-default'),
        findsOneWidget,
        reason: 'stays open',
      );

      ui.client.finish();
      await settleUi(tester);
      expect(ui.client.chosen, _soft, reason: 'the chosen voice is back');
      expect(ui.storage.readSettings().voiceName, _soft.name);
      expect(ui.storage.readSettings().voiceLocale, _soft.locale);
    });

    testWidgets('puts the phone default back after previewing a voice', (
      tester,
    ) async {
      ui.client.available = [_soft];
      await openPage(tester);
      await openField(tester);
      await tester.tap(_key('voice-preview-${_soft.name}'));
      await settleUi(tester);
      expect(ui.client.spoken, [voiceSampleText]);
      expect(ui.client.chosen, isNull);
      expect(ui.storage.readSettings().voiceName, isNull);
    });

    testWidgets('puts the chosen voice back even when it cannot be said', (
      tester,
    ) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _soft.name,
          voiceLocale: _soft.locale,
        ),
      );
      ui.client.available = [_soft, _deep];
      await openPage(tester);
      await openField(tester);
      ui.client.failNext = true;
      await tester.tap(_key('voice-preview-${_deep.name}'));
      await settleUi(tester);
      expect(tester.takeException(), isNull);
      expect(find.text("Couldn't play the sample"), findsOneWidget);
      expect(ui.client.chosen, _soft);
    });
  });

  group('the badge', () {
    Finder badge(String text) => find.text(text);

    testWidgets('says offline for a voice that needs no network', (
      tester,
    ) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _soft.name,
          voiceLocale: _soft.locale,
        ),
      );
      ui.client.available = [_soft, _clear];
      await openPage(tester);
      expect(badge('On this phone, offline'), findsOneWidget);
      expect(badge('Needs network'), findsNothing);
      expect(badge("Your phone's own voice"), findsNothing);
      expect(find.byIcon(Icons.smartphone_rounded), findsOneWidget);
    });

    testWidgets('says it needs the network for a voice that does', (
      tester,
    ) async {
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: _clear.name,
          voiceLocale: _clear.locale,
        ),
      );
      ui.client.available = [_soft, _clear];
      await openPage(tester);
      expect(badge('Needs network'), findsOneWidget);
      expect(badge('On this phone, offline'), findsNothing);
      expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
      expect(find.byIcon(Icons.smartphone_rounded), findsNothing);
    });

    testWidgets('says the phone default is the phone\'s own voice', (
      tester,
    ) async {
      ui.client.available = [_soft];
      await openPage(tester);
      expect(badge("Your phone's own voice"), findsOneWidget);
      expect(find.byIcon(Icons.smartphone_rounded), findsOneWidget);
    });

    testWidgets('says the same for a voice that cannot be told', (
      tester,
    ) async {
      const mystery = SpeechVoice(name: 'Samantha', locale: 'en-US');
      ui = AssistantUi(
        settings: AssistantSettings(
          voiceName: mystery.name,
          voiceLocale: mystery.locale,
        ),
      );
      ui.client.available = [mystery];
      await openPage(tester);
      expect(badge("Your phone's own voice"), findsOneWidget);
    });

    testWidgets('follows the choice', (tester) async {
      ui.client.available = [_soft, _clear];
      await openPage(tester);
      await openField(tester);
      await tester.tap(_key('voice-option-${_clear.name}'));
      await settleUi(tester);
      expect(badge('Needs network'), findsOneWidget);
      await openField(tester);
      await tester.tap(_key('voice-option-${_soft.name}'));
      await settleUi(tester);
      expect(badge('On this phone, offline'), findsOneWidget);
    });

    testWidgets('says the phone\'s own voice for one that is not installed', (
      tester,
    ) async {
      ui = AssistantUi(
        settings: const AssistantSettings(
          voiceName: 'en-au-x-gone-network',
          voiceLocale: 'en-AU',
        ),
      );
      ui.client.available = [_soft];
      await openPage(tester);
      // Nothing is known of it, whatever its name ends with.
      expect(badge("Your phone's own voice"), findsOneWidget);
      expect(badge('Needs network'), findsNothing);
    });
  });

  group('the two switches', () {
    Switch sw(WidgetTester tester, String key) =>
        tester.widget<Switch>(_key(key));

    testWidgets('are cards with an icon, a title and a line', (tester) async {
      await openPage(tester);
      const cards = {
        'spoken': (
          Icons.record_voice_over_outlined,
          'Speak replies',
          'Say "Playing" and the song name',
        ),
        'captions': (
          Icons.closed_caption_outlined,
          'Captions in voice mode',
          'Show the words under the orb',
        ),
      };
      for (final MapEntry(:key, :value) in cards.entries) {
        final row = _key('settings-row-$key');
        expect(row, findsOneWidget, reason: key);
        expect(
          find.descendant(of: row, matching: find.byIcon(value.$1)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: row, matching: find.text(value.$2)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: row, matching: find.text(value.$3)),
          findsOneWidget,
        );
        expect(_key('settings-switch-$key'), findsOneWidget);
      }
    });

    testWidgets('start on, as nothing has been saved', (tester) async {
      await openPage(tester);
      expect(sw(tester, 'settings-switch-spoken').value, isTrue);
      expect(sw(tester, 'settings-switch-captions').value, isTrue);
    });

    testWidgets('voice mode has no switch to close itself after music', (
      tester,
    ) async {
      await openPage(tester);
      expect(_key('settings-row-close-after-music'), findsNothing);
      expect(find.text('Close voice mode after music starts'), findsNothing);
    });

    testWidgets('start from what was saved and save a change', (tester) async {
      ui = AssistantUi(
        settings: const AssistantSettings(spokenReplies: false, captions: true),
      );
      await openPage(tester);
      expect(sw(tester, 'settings-switch-spoken').value, isFalse);

      await tester.tap(_key('settings-switch-spoken'));
      await tester.tap(_key('settings-switch-captions'));
      await tester.pump();
      final saved = ui.storage.readSettings();
      expect(saved.spokenReplies, isTrue);
      expect(saved.captions, isFalse);
    });

    testWidgets('the video call microphone switch starts on', (tester) async {
      await openPage(tester);
      await tester.ensureVisible(_key('settings-row-video-call-mic'));
      expect(
        find.descendant(
          of: _key('settings-row-video-call-mic'),
          matching: find.text('Video call microphone'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _key('settings-row-video-call-mic'),
          matching: find.text('Hear me from further away'),
        ),
        findsOneWidget,
      );
      expect(sw(tester, 'settings-switch-video-call-mic').value, isTrue);
    });

    testWidgets('the video call microphone can be turned off and on', (
      tester,
    ) async {
      await openPage(tester);
      await tester.ensureVisible(_key('settings-switch-video-call-mic'));
      await tester.tap(_key('settings-switch-video-call-mic'));
      await tester.pump();
      expect(sw(tester, 'settings-switch-video-call-mic').value, isFalse);
      expect(ui.storage.readSettings().videoCallMic, isFalse);
      expect(ui.storage.readSettings().spokenReplies, isTrue);
      await tester.tap(_key('settings-row-video-call-mic'));
      await tester.pump();
      expect(ui.storage.readSettings().videoCallMic, isTrue);
    });

    testWidgets('the video call microphone starts from what was saved', (
      tester,
    ) async {
      ui = AssistantUi(settings: const AssistantSettings(videoCallMic: false));
      await openPage(tester);
      await tester.ensureVisible(_key('settings-switch-video-call-mic'));
      expect(sw(tester, 'settings-switch-video-call-mic').value, isFalse);
    });

    testWidgets('tapping a card flips its switch', (tester) async {
      await openPage(tester);
      for (final key in ['spoken', 'captions']) {
        await tester.tap(_key('settings-row-$key'));
        await tester.pump();
        expect(sw(tester, 'settings-switch-$key').value, isFalse, reason: key);
      }
      final saved = ui.storage.readSettings();
      expect(saved.spokenReplies, isFalse);
      expect(saved.captions, isFalse);
    });

    testWidgets('each card reads as one labelled switch', (tester) async {
      final handle = tester.ensureSemantics();
      await openPage(tester);
      final node = tester.getSemantics(_key('settings-row-spoken'));
      expect(node.label, contains('Speak replies'));
      expect(node.label, contains('Say "Playing" and the song name'));
      expect(
        node.getSemanticsData().flagsCollection.isToggled,
        isNot(Tristate.none),
      );
      expect(
        node.getSemanticsData().flagsCollection.isToggled,
        Tristate.isTrue,
      );
      handle.dispose();
    });
  });

  group('the Contacts row', () {
    Future<FakeContacts> openWith(
      WidgetTester tester,
      ContactsStatus status, {
      bool refused = false,
    }) async {
      final contacts = FakeContacts(status);
      setPhone(tester);
      await tester.pumpWidget(
        ui.app(
          const AssistantSettingsPage(),
          extraOverrides: [
            contactsPortProvider.overrideWithValue(contacts),
            if (refused)
              contactsPromptRefusedProvider.overrideWith((ref) => true),
          ],
        ),
      );
      await settleUi(tester);
      return contacts;
    }

    Finder inRow(Finder f) =>
        find.descendant(of: _key('settings-row-contacts'), matching: f);

    testWidgets('says on when Contacts is allowed', (tester) async {
      await openWith(tester, ContactsStatus.granted);
      expect(inRow(find.text('Contacts')), findsOneWidget);
      expect(inRow(find.text('On')), findsOneWidget);
    });

    testWidgets('says off after a refusal in this run', (tester) async {
      await openWith(tester, ContactsStatus.denied, refused: true);
      expect(inRow(find.text('Off')), findsOneWidget);
    });

    testWidgets('says off when the person chose do not ask again', (
      tester,
    ) async {
      await openWith(tester, ContactsStatus.permanentlyDenied);
      expect(inRow(find.text('Off')), findsOneWidget);
    });

    testWidgets('says not asked yet when nothing was refused', (tester) async {
      await openWith(tester, ContactsStatus.denied);
      expect(inRow(find.text('Not asked yet')), findsOneWidget);
    });

    testWidgets('Open settings opens the phone settings', (tester) async {
      final contacts = await openWith(tester, ContactsStatus.denied);
      await tester.ensureVisible(_key('settings-contacts-open'));
      await tester.tap(_key('settings-contacts-open'));
      await settleUi(tester);
      expect(contacts.settingsOpened, 1);
      expect(contacts.requests, 0);
    });

    testWidgets('never asks for the permission by itself', (tester) async {
      final contacts = await openWith(tester, ContactsStatus.denied);
      expect(contacts.requests, 0);
      expect(contacts.reads, 0);
    });

    testWidgets('reads the status again when the app comes back', (
      tester,
    ) async {
      final contacts = await openWith(tester, ContactsStatus.denied);
      expect(inRow(find.text('Not asked yet')), findsOneWidget);
      contacts.current = ContactsStatus.granted;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settleUi(tester);
      expect(inRow(find.text('On')), findsOneWidget);
    });

    testWidgets('reads as one labelled row to a screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      await openWith(tester, ContactsStatus.granted);
      expect(find.bySemanticsLabel(RegExp(r'Contacts\s+On')), findsWidgets);
      handle.dispose();
    });
  });
  group('the direct calls switch', () {
    const row = 'settings-row-direct-calls';
    const switchKey = 'settings-switch-direct-calls';

    Future<FakeDialer> openWith(
      WidgetTester tester, {
      bool allowed = false,
      bool answer = true,
      AssistantSettings? settings,
    }) async {
      final dialer = FakeDialer()
        ..callAllowed = allowed
        ..permissionAnswer = answer;
      if (settings != null) await ui.storage.writeSettings(settings);
      setPhone(tester);
      await tester.pumpWidget(
        ui.app(
          const AssistantSettingsPage(),
          extraOverrides: [
            contactsPortProvider.overrideWithValue(
              FakeContacts(ContactsStatus.granted),
            ),
            dialerPortProvider.overrideWithValue(dialer),
          ],
        ),
      );
      await settleUi(tester);
      return dialer;
    }

    Switch direct(WidgetTester tester) =>
        tester.widget<Switch>(_key(switchKey));

    testWidgets('sits under Contacts, on, with the plain name', (tester) async {
      await openWith(tester);
      expect(_key(row), findsOneWidget);
      expect(
        find.descendant(
          of: _key(row),
          matching: find.text('Place calls without opening the phone app'),
        ),
        findsOneWidget,
      );
      expect(direct(tester).value, isTrue, reason: 'on by default');
      expect(
        tester.getTopLeft(_key(row)).dy,
        greaterThan(tester.getTopLeft(_key('settings-row-contacts')).dy),
      );
    });

    testWidgets('never asks for the permission by itself', (tester) async {
      final dialer = await openWith(tester);
      expect(dialer.permissionRequests, 0);
      expect(ui.storage.readSettings().placeCallsDirectly, isTrue);
    });

    testWidgets(
      'on without the permission says it is asked at the first call',
      (tester) async {
        await openWith(tester);
        expect(
          find.descendant(
            of: _key(row),
            matching: find.textContaining('You are asked at your first call'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('on with the permission says a sure name rings at once', (
      tester,
    ) async {
      await openWith(tester, allowed: true);
      expect(
        find.descendant(
          of: _key(row),
          matching: find.textContaining('rings at once'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('turning it on asks Android, and on a yes it stays on', (
      tester,
    ) async {
      final dialer = await openWith(
        tester,
        settings: const AssistantSettings(placeCallsDirectly: false),
      );
      await tester.ensureVisible(_key(switchKey));
      await tester.tap(_key(switchKey));
      await settleUi(tester);
      expect(dialer.permissionRequests, 1);
      expect(direct(tester).value, isTrue);
      expect(ui.storage.readSettings().placeCallsDirectly, isTrue);
    });

    testWidgets('a refusal leaves it off and says calls open the phone app', (
      tester,
    ) async {
      final dialer = await openWith(
        tester,
        answer: false,
        settings: const AssistantSettings(placeCallsDirectly: false),
      );
      await tester.ensureVisible(_key(switchKey));
      await tester.tap(_key(switchKey));
      await settleUi(tester);
      expect(dialer.permissionRequests, 1);
      expect(direct(tester).value, isFalse);
      expect(ui.storage.readSettings().placeCallsDirectly, isFalse);
      expect(
        find.descendant(
          of: _key(row),
          matching: find.textContaining('phone app'),
        ),
        findsWidgets,
      );
    });

    testWidgets('tapping the card turns it on like the switch', (tester) async {
      final dialer = await openWith(
        tester,
        settings: const AssistantSettings(placeCallsDirectly: false),
      );
      await tester.ensureVisible(_key(row));
      await tester.tap(_key(row));
      await settleUi(tester);
      expect(dialer.permissionRequests, 1);
      expect(direct(tester).value, isTrue);
    });

    testWidgets('turning it off does not ask and is saved', (tester) async {
      final dialer = await openWith(tester, allowed: true);
      expect(direct(tester).value, isTrue);
      await tester.ensureVisible(_key(switchKey));
      await tester.tap(_key(switchKey));
      await settleUi(tester);
      expect(dialer.permissionRequests, 0);
      expect(direct(tester).value, isFalse);
      expect(ui.storage.readSettings().placeCallsDirectly, isFalse);
    });

    testWidgets('on with the permission taken back says the phone app opens', (
      tester,
    ) async {
      await openWith(tester, allowed: false);
      expect(
        find.descendant(
          of: _key(row),
          matching: find.textContaining('Phone permission is not allowed yet'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('turning another switch leaves this one alone', (tester) async {
      await openWith(tester);
      await tester.tap(_key('settings-switch-captions'));
      await tester.pump();
      expect(ui.storage.readSettings().placeCallsDirectly, isTrue);
    });

    testWidgets('reads as one labelled switch to a screen reader', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await openWith(tester);
      final node = tester.getSemantics(_key(row));
      expect(node.label, contains('Place calls without opening the phone app'));
      expect(
        node.getSemanticsData().flagsCollection.isToggled,
        Tristate.isTrue,
      );
      handle.dispose();
    });
  });
}
