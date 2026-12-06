import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/queue_tools.dart';

import '../support/screen_harness.dart';

const _shuffle = Key('queue-shuffle');
const _repeat = Key('queue-repeat');
const _clear = Key('queue-clear');

Future<FakeHandler> _open(
  WidgetTester tester, {
  FakeHandler? handler,
  double textScale = 1.0,
  double width = 360,
}) async {
  final h = handler ?? FakeHandler();
  setPhone(tester, width: width, textScale: textScale);
  await tester.pumpWidget(
    host(
      Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: QueueTools(handler: h),
        ),
      ),
      handler: h,
    ),
  );
  await settleScreen(tester, rounds: 2);
  return h;
}

/// Lets a stream value reach the pills.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Color _iconColor(WidgetTester tester, Key pill) => tester
    .widget<Icon>(
      find.descendant(of: find.byKey(pill), matching: find.byType(Icon)),
    )
    .color!;

Color _labelColor(WidgetTester tester, Key pill, String label) => tester
    .widget<Text>(
      find.descendant(of: find.byKey(pill), matching: find.text(label)),
    )
    .style!
    .color!;

IconData _iconOf(WidgetTester tester, Key pill) => tester
    .widget<Icon>(
      find.descendant(of: find.byKey(pill), matching: find.byType(Icon)),
    )
    .icon!;

Color _accent(WidgetTester tester) =>
    tester.element(find.byKey(const Key('queue-tools'))).accent.color;

final _dialog = find.byType(AlertDialog);

void main() {
  setUpAll(loadBundledFonts);

  group('the row', () {
    testWidgets('three pills, each with its icon and its name', (tester) async {
      await _open(tester);
      expect(find.byKey(const Key('queue-tools')), findsOneWidget);
      for (final (key, icon, name) in [
        (_shuffle, Icons.shuffle_rounded, 'Shuffle'),
        (_repeat, Icons.repeat_rounded, 'Repeat'),
        (_clear, Icons.delete_sweep_rounded, 'Clear'),
      ]) {
        final pill = find.byKey(key);
        expect(pill, findsOneWidget, reason: name);
        expect(
          find.descendant(of: pill, matching: find.text(name)),
          findsOneWidget,
          reason: name,
        );
        expect(
          find.descendant(of: pill, matching: find.byIcon(icon)),
          findsOneWidget,
          reason: name,
        );
        expect(tester.getSize(find.byIcon(icon)), const Size(24, 24));
      }
    });

    testWidgets('equal pills, 48 high, 8 apart, a gutter on each side', (
      tester,
    ) async {
      await _open(tester);
      final s = tester.getRect(find.byKey(_shuffle));
      final r = tester.getRect(find.byKey(_repeat));
      final c = tester.getRect(find.byKey(_clear));
      expect(s.left, TempoTokens.size.gutter);
      expect(c.right, 360 - TempoTokens.size.gutter);
      expect(r.left - s.right, 8);
      expect(c.left - r.right, 8);
      expect(s.width, closeTo(r.width, 0.01));
      expect(r.width, closeTo(c.width, 0.01));
      for (final rect in [s, r, c]) {
        expect(rect.height, 48);
        expect(rect.height, greaterThanOrEqualTo(44));
      }
      // 8 dp above the pills, none below.
      expect(s.top, 8);
      expect(tester.getSize(find.byKey(const Key('queue-tools'))).height, 56);
    });

    testWidgets('fully round pills on the second surface colour', (
      tester,
    ) async {
      await _open(tester);
      for (final key in [_shuffle, _repeat, _clear]) {
        final material = tester.widget<Material>(
          find
              .descendant(of: find.byKey(key), matching: find.byType(Material))
              .first,
        );
        expect(material.color, TempoTokens.colors.surface2);
        expect(material.borderRadius, TempoTokens.radius.pillAll);
      }
    });

    testWidgets('names are in the chip style and the normal text colour', (
      tester,
    ) async {
      await _open(tester);
      final chip = TempoTokens.type.chip;
      for (final (key, name) in [
        (_shuffle, 'Shuffle'),
        (_repeat, 'Repeat'),
        (_clear, 'Clear'),
      ]) {
        final style = tester
            .widget<Text>(
              find.descendant(of: find.byKey(key), matching: find.text(name)),
            )
            .style!;
        expect(style.fontSize, chip.fontSize);
        expect(style.fontWeight, chip.fontWeight);
        expect(style.fontFamily, chip.fontFamily);
        expect(style.color, TempoTokens.colors.text);
      }
    });

    testWidgets('every pill is at least 44 high', (tester) async {
      await _open(tester);
      for (final key in [_shuffle, _repeat, _clear]) {
        expect(
          tester.getSize(find.byKey(key)).height,
          greaterThanOrEqualTo(44),
        );
      }
    });
  });

  group('shuffle', () {
    testWidgets('a tap asks the handler to toggle shuffle', (tester) async {
      final h = await _open(tester);
      await tester.tap(find.byKey(_shuffle));
      await tester.pump();
      expect(h.shuffles, 1);
      expect(h.loopCycles, 0);
      expect(h.clears, 0);
    });

    testWidgets('off: icon and name in the normal text colour', (tester) async {
      await _open(tester);
      expect(_iconColor(tester, _shuffle), TempoTokens.colors.text);
      expect(_labelColor(tester, _shuffle, 'Shuffle'), TempoTokens.colors.text);
    });

    testWidgets('on: icon and name in the accent, and back when off', (
      tester,
    ) async {
      final h = await _open(tester);
      h.fakePlayer.setShuffle(true);
      await _flush(tester);
      final accent = _accent(tester);
      expect(accent, isNot(TempoTokens.colors.text));
      expect(_iconColor(tester, _shuffle), accent);
      expect(_labelColor(tester, _shuffle, 'Shuffle'), accent);
      h.fakePlayer.setShuffle(false);
      await _flush(tester);
      expect(_iconColor(tester, _shuffle), TempoTokens.colors.text);
      expect(_labelColor(tester, _shuffle, 'Shuffle'), TempoTokens.colors.text);
    });

    testWidgets('already on when the row opens', (tester) async {
      final h = FakeHandler()..fakePlayer.fakeShuffle = true;
      await _open(tester, handler: h);
      expect(_iconColor(tester, _shuffle), _accent(tester));
    });

    testWidgets('a screen reader hears a toggle button, on or off', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final h = await _open(tester);
      var node = tester.getSemantics(find.byKey(_shuffle));
      expect(node.label, 'Shuffle');
      var data = node.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.flagsCollection.isToggled, Tristate.isFalse);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      h.fakePlayer.setShuffle(true);
      await _flush(tester);
      node = tester.getSemantics(find.byKey(_shuffle));
      data = node.getSemanticsData();
      expect(data.flagsCollection.isToggled, Tristate.isTrue);
      semantics.dispose();
    });
  });

  group('repeat', () {
    testWidgets('a tap asks the handler to cycle the repeat mode', (
      tester,
    ) async {
      final h = await _open(tester);
      await tester.tap(find.byKey(_repeat));
      await tester.pump();
      expect(h.loopCycles, 1);
      expect(h.shuffles, 0);
      expect(h.clears, 0);
    });

    testWidgets('off: repeat icon, normal colours', (tester) async {
      await _open(tester);
      expect(_iconOf(tester, _repeat), Icons.repeat_rounded);
      expect(_iconColor(tester, _repeat), TempoTokens.colors.text);
      expect(_labelColor(tester, _repeat, 'Repeat'), TempoTokens.colors.text);
    });

    testWidgets('all: repeat icon in the accent', (tester) async {
      final h = await _open(tester);
      h.fakePlayer.setLoop(LoopMode.all);
      await _flush(tester);
      expect(_iconOf(tester, _repeat), Icons.repeat_rounded);
      expect(_iconColor(tester, _repeat), _accent(tester));
      expect(_labelColor(tester, _repeat, 'Repeat'), _accent(tester));
    });

    testWidgets('one: repeat one icon in the accent', (tester) async {
      final h = await _open(tester);
      h.fakePlayer.setLoop(LoopMode.one);
      await _flush(tester);
      expect(_iconOf(tester, _repeat), Icons.repeat_one_rounded);
      expect(_iconColor(tester, _repeat), _accent(tester));
      expect(_labelColor(tester, _repeat, 'Repeat'), _accent(tester));
      h.fakePlayer.setLoop(LoopMode.off);
      await _flush(tester);
      expect(_iconOf(tester, _repeat), Icons.repeat_rounded);
      expect(_iconColor(tester, _repeat), TempoTokens.colors.text);
    });

    testWidgets('a screen reader hears Repeat and the mode in words', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final h = await _open(tester);
      for (final (mode, word) in [
        (LoopMode.off, 'off'),
        (LoopMode.all, 'all'),
        (LoopMode.one, 'one'),
      ]) {
        h.fakePlayer.setLoop(mode);
        await _flush(tester);
        final node = tester.getSemantics(find.byKey(_repeat));
        expect(node.label, 'Repeat');
        expect(node.value, word);
        final data = node.getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
      }
      semantics.dispose();
    });
  });

  group('clear', () {
    testWidgets('a tap asks first and clears nothing yet', (tester) async {
      final h = await _open(tester);
      expect(_dialog, findsNothing);
      await tester.tap(find.byKey(_clear));
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);
      expect(find.text('Clear the queue?'), findsOneWidget);
      expect(
        find.text(
          'This stops the music and takes every song out of the queue.',
        ),
        findsOneWidget,
      );
      expect(h.clears, 0);
    });

    testWidgets('Cancel closes the dialog and keeps the queue', (tester) async {
      final h = FakeHandler()
        ..nowPlaying(track(1), queue: [track(1), track(2)]);
      await _open(tester, handler: h);
      await tester.tap(find.byKey(_clear));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(h.clears, 0);
      expect(h.fakeTracks, hasLength(2));
    });

    testWidgets('tapping outside the dialog does nothing', (tester) async {
      final h = await _open(tester);
      await tester.tap(find.byKey(_clear));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(h.clears, 0);
    });

    testWidgets('Clear in the dialog clears the queue once', (tester) async {
      final h = FakeHandler()
        ..nowPlaying(track(1), queue: [track(1), track(2)]);
      await _open(tester, handler: h);
      await tester.tap(find.byKey(_clear));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-clear-queue')));
      await tester.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(h.clears, 1);
      expect(h.fakeTracks, isEmpty);
    });

    testWidgets('the confirm button is red with dark text', (tester) async {
      await _open(tester);
      await tester.tap(find.byKey(_clear));
      await tester.pumpAndSettle();
      final button = tester.widget<FilledButton>(
        find.byKey(const Key('confirm-clear-queue')),
      );
      expect(
        button.style?.backgroundColor?.resolve({}),
        TempoTokens.colors.danger,
      );
      expect(
        button.style?.foregroundColor?.resolve({}),
        TempoTokens.colors.onAccentDark,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('confirm-clear-queue')),
          matching: find.text('Clear'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a screen reader hears a button called Clear', (tester) async {
      final semantics = tester.ensureSemantics();
      await _open(tester);
      final node = tester.getSemantics(find.byKey(_clear));
      expect(node.label, 'Clear');
      final data = node.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      semantics.dispose();
    });
  });

  group('layout', () {
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('no overflow at ${scale}x text on a 360 dp phone', (
        tester,
      ) async {
        final h = await _open(tester, textScale: scale);
        h.fakePlayer.setShuffle(true);
        h.fakePlayer.setLoop(LoopMode.one);
        await _flush(tester);
        expect(tester.takeException(), isNull);
        for (final (key, icon) in [
          (_shuffle, Icons.shuffle_rounded),
          (_repeat, Icons.repeat_one_rounded),
          (_clear, Icons.delete_sweep_rounded),
        ]) {
          final pill = tester.getRect(find.byKey(key));
          expect(pill.height, 48);
          // The name may shrink, the icon never does.
          final glyph = find.descendant(
            of: find.byKey(key),
            matching: find.byIcon(icon),
          );
          expect(tester.getSize(glyph), const Size(24, 24));
          expect(pill.contains(tester.getRect(glyph).center), isTrue);
        }
      });
    }

    testWidgets('every name stays inside its pill at 1.3x', (tester) async {
      await _open(tester, textScale: 1.3);
      for (final (key, name) in [
        (_shuffle, 'Shuffle'),
        (_repeat, 'Repeat'),
        (_clear, 'Clear'),
      ]) {
        final pill = tester.getRect(find.byKey(key));
        final text = tester.getRect(
          find.descendant(of: find.byKey(key), matching: find.text(name)),
        );
        expect(pill.contains(text.topLeft), isTrue, reason: name);
        expect(pill.contains(text.bottomRight), isTrue, reason: name);
      }
    });
  });
}
