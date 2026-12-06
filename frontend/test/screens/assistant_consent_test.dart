import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/assistant/status.dart';
import 'package:tempo/src/views/assistant/consent_view.dart';

import '../assistant/support.dart' show testConsent;
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart';

const _accept = Key('assistant-consent-accept');
const _decline = Key('assistant-consent-decline');
const _more = Key('assistant-consent-more');
const _sentCard = Key('assistant-consent-sent');
const _notSentCard = Key('assistant-consent-not-sent');

/// What an older server answers: the full note and the two lists, nothing else.
const _oldConsent = AssistantConsent(
  version: 1,
  recipient: 'Google',
  text: 'To answer, the assistant sends your messages to Google.',
  sent: ['What you type.', 'What is playing.'],
  notSent: ['Your music files.', 'Your passwords.'],
);

void main() {
  setUpAll(loadBundledFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late AssistantUi ui;
  late int accepted;
  late int declined;
  setUp(() {
    ui = AssistantUi();
    accepted = 0;
    declined = 0;
  });
  tearDown(() => ui.dispose());

  Future<void> open(
    WidgetTester tester, {
    AssistantConsent consent = testConsent,
    double textScale = 1.0,
  }) => showAssistant(
    tester,
    ui,
    Scaffold(
      body: ConsentView(
        consent: consent,
        onAccept: () => accepted++,
        onDecline: () => declined++,
      ),
    ),
    textScale: textScale,
  );

  ScrollableState scroller(WidgetTester tester) =>
      tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(ConsentView),
          matching: find.byType(Scrollable),
        ),
      );

  Future<void> expand(WidgetTester tester) async {
    // At a large text size the button is below the fold until scrolled to.
    await tester.ensureVisible(find.byKey(_more));
    await tester.pump();
    await tester.tap(find.byKey(_more));
    await settleUi(tester);
  }

  final lockIcon = find.byIcon(Icons.lock_outline_rounded);

  group('the short note', () {
    testWidgets('opens with the lock, the title and one plain sentence', (
      tester,
    ) async {
      await open(tester);
      expect(lockIcon, findsOneWidget);
      expect(find.byIcon(Icons.auto_awesome_rounded), findsNothing);
      expect(find.text('Before you start'), findsOneWidget);
      expect(find.text(testConsent.summary!), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('has a Sent card and a Never sent card with the short lines', (
      tester,
    ) async {
      await open(tester);
      final sent = find.byKey(_sentCard);
      final notSent = find.byKey(_notSentCard);
      expect(sent, findsOneWidget);
      expect(notSent, findsOneWidget);
      expect(
        find.descendant(of: sent, matching: find.text('Sent')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: sent,
          matching: find.byIcon(Icons.arrow_upward_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: sent, matching: find.text(testConsent.sentShort!)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: notSent, matching: find.text('Never sent')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: notSent,
          matching: find.byIcon(Icons.block_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: notSent,
          matching: find.text(testConsent.notSentShort!),
        ),
        findsOneWidget,
      );
      // The first card sits above the second.
      expect(
        tester.getTopLeft(sent).dy,
        lessThan(tester.getTopLeft(notSent).dy),
      );
    });

    testWidgets('shows the warning under the cards, as plain text', (
      tester,
    ) async {
      await open(tester);
      final warning = find.text(testConsent.warning!);
      expect(warning, findsOneWidget);
      expect(
        find.ancestor(of: warning, matching: find.byKey(_sentCard)),
        findsNothing,
      );
      expect(
        find.ancestor(of: warning, matching: find.byKey(_notSentCard)),
        findsNothing,
      );
      expect(
        tester.getTopLeft(warning).dy,
        greaterThan(tester.getBottomLeft(find.byKey(_notSentCard)).dy),
      );
    });

    testWidgets('hides the warning when the server sends none', (tester) async {
      await open(
        tester,
        consent: AssistantConsent(
          version: testConsent.version,
          recipient: testConsent.recipient,
          text: testConsent.text,
          sent: testConsent.sent,
          notSent: testConsent.notSent,
          summary: testConsent.summary,
          sentShort: testConsent.sentShort,
          notSentShort: testConsent.notSentShort,
        ),
      );
      expect(find.text(testConsent.warning!), findsNothing);
      expect(find.text(testConsent.summary!), findsOneWidget);
      expect(find.byKey(_sentCard), findsOneWidget);
      expect(find.byKey(_more), findsOneWidget);
    });

    testWidgets('keeps the full note and both lists out of sight at first', (
      tester,
    ) async {
      await open(tester);
      expect(find.text(testConsent.text), findsNothing);
      expect(find.text(testConsent.sent.single), findsNothing);
      expect(find.text(testConsent.notSent.single), findsNothing);
      expect(find.text('WHAT IS SENT'), findsNothing);
      expect(find.text('WHAT IS NOT SENT'), findsNothing);
      expect(find.text('Read the full note'), findsOneWidget);
      expect(find.byIcon(Icons.expand_more_rounded), findsOneWidget);
      expect(find.byIcon(Icons.expand_less_rounded), findsNothing);
    });

    testWidgets('Read the full note opens the whole note in place', (
      tester,
    ) async {
      await open(tester);
      await expand(tester);
      expect(find.text(testConsent.text), findsOneWidget);
      expect(find.text('WHAT IS SENT'), findsOneWidget);
      expect(find.text('WHAT IS NOT SENT'), findsOneWidget);
      expect(find.text(testConsent.sent.single), findsOneWidget);
      expect(find.text(testConsent.notSent.single), findsOneWidget);
      // What was on screen stays.
      expect(find.text(testConsent.summary!), findsOneWidget);
      expect(find.text(testConsent.sentShort!), findsOneWidget);
      expect(find.text(testConsent.warning!), findsOneWidget);
      // The button flips.
      expect(find.text('Read the full note'), findsNothing);
      expect(find.text('Hide the full note'), findsOneWidget);
      expect(find.byIcon(Icons.expand_less_rounded), findsOneWidget);
      expect(find.byIcon(Icons.expand_more_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Hide the full note closes it again', (tester) async {
      await open(tester);
      await expand(tester);
      await expand(tester);
      expect(find.text(testConsent.text), findsNothing);
      expect(find.text(testConsent.sent.single), findsNothing);
      expect(find.text(testConsent.notSent.single), findsNothing);
      expect(find.text('Read the full note'), findsOneWidget);
      expect(find.byIcon(Icons.expand_more_rounded), findsOneWidget);
    });

    testWidgets('the Read the full note button is at least 44 tall', (
      tester,
    ) async {
      await open(tester);
      expect(
        tester.getSize(find.byKey(_more)).height,
        greaterThanOrEqualTo(44),
      );
    });
  });

  group('on a phone', () {
    testWidgets('the collapsed screen fits without scrolling', (tester) async {
      await open(tester);
      expect(scroller(tester).position.maxScrollExtent, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Agree and Not now are both on screen without scrolling', (
      tester,
    ) async {
      await open(tester);
      final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
      for (final key in [_accept, _decline]) {
        final r = tester.getRect(find.byKey(key));
        expect(r.top, greaterThanOrEqualTo(0));
        expect(r.bottom, lessThanOrEqualTo(screen.height));
        expect(find.byKey(key).hitTestable(), findsOneWidget);
      }
      // Nothing of the note runs under the buttons.
      final lastText = tester.getBottomLeft(find.byKey(_more)).dy;
      expect(
        lastText,
        lessThanOrEqualTo(tester.getTopLeft(find.byKey(_accept)).dy),
      );
    });

    testWidgets('the buttons stay pinned when the note is open', (
      tester,
    ) async {
      await open(tester);
      final before = tester.getTopLeft(find.byKey(_accept));
      await expand(tester);
      expect(tester.getTopLeft(find.byKey(_accept)), before);
      expect(find.byKey(_accept).hitTestable(), findsOneWidget);
      expect(find.byKey(_decline).hitTestable(), findsOneWidget);
      // The note is longer than the room, so it scrolls above the buttons.
      expect(scroller(tester).position.maxScrollExtent, greaterThan(0));
    });

    testWidgets('large text scrolls above the buttons and nothing overflows', (
      tester,
    ) async {
      await open(tester, textScale: 2.0);
      expect(tester.takeException(), isNull);
      expect(scroller(tester).position.maxScrollExtent, greaterThan(0));
      expect(find.byKey(_accept).hitTestable(), findsOneWidget);
      expect(find.byKey(_decline).hitTestable(), findsOneWidget);
      await expand(tester);
      expect(tester.takeException(), isNull);
      await tester.dragUntilVisible(
        find.text(testConsent.notSent.single),
        find.byType(SingleChildScrollView),
        const Offset(0, -120),
      );
      expect(find.text(testConsent.notSent.single), findsOneWidget);
      expect(find.byKey(_accept).hitTestable(), findsOneWidget);
    });
  });

  group('an older server', () {
    testWidgets('puts the full text where the summary goes', (tester) async {
      await open(tester, consent: _oldConsent);
      expect(find.text(_oldConsent.text), findsOneWidget);
      expect(find.text('Before you start'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lists the full items in the Sent and Never sent cards', (
      tester,
    ) async {
      await open(tester, consent: _oldConsent);
      expect(
        find.descendant(
          of: find.byKey(_sentCard),
          matching: find.text('What you type.\nWhat is playing.'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(_notSentCard),
          matching: find.text('Your music files.\nYour passwords.'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(_sentCard), matching: find.text('Sent')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(_notSentCard),
          matching: find.text('Never sent'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('has no warning and no Read the full note button', (
      tester,
    ) async {
      await open(tester, consent: _oldConsent);
      expect(find.byKey(_more), findsNothing);
      expect(find.text('Read the full note'), findsNothing);
      expect(find.text('WHAT IS SENT'), findsNothing);
      expect(find.text(testConsent.warning!), findsNothing);
      // The text is shown once, not twice.
      expect(find.text(_oldConsent.text), findsOneWidget);
    });

    testWidgets('still fits and can be agreed to', (tester) async {
      await open(tester, consent: _oldConsent);
      expect(scroller(tester).position.maxScrollExtent, 0);
      await tester.tap(find.byKey(_accept));
      expect(accepted, 1);
    });

    testWidgets('a card with nothing to say is left out', (tester) async {
      await open(
        tester,
        consent: const AssistantConsent(
          version: 1,
          recipient: 'Google',
          text: 'To answer, the assistant sends your messages to Google.',
          sent: ['What you type.'],
          notSent: [],
        ),
      );
      expect(find.byKey(_sentCard), findsOneWidget);
      expect(find.byKey(_notSentCard), findsNothing);
    });
  });

  group('the buttons', () {
    testWidgets('Agree and continue calls back', (tester) async {
      await open(tester);
      expect(find.text('Agree and continue'), findsOneWidget);
      await tester.tap(find.byKey(_accept));
      expect(accepted, 1);
      expect(declined, 0);
    });

    testWidgets('Not now calls back', (tester) async {
      await open(tester);
      expect(find.text('Not now'), findsOneWidget);
      await tester.tap(find.byKey(_decline));
      expect(declined, 1);
      expect(accepted, 0);
    });

    testWidgets('both still work with the note open', (tester) async {
      await open(tester);
      await expand(tester);
      await tester.tap(find.byKey(_accept));
      await tester.tap(find.byKey(_decline));
      expect(accepted, 1);
      expect(declined, 1);
    });

    testWidgets('opening the note calls neither', (tester) async {
      await open(tester);
      await expand(tester);
      expect(accepted, 0);
      expect(declined, 0);
    });
  });
}
