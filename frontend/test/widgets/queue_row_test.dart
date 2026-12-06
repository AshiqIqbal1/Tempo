import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/queue_row.dart';

import '../support/screen_harness.dart';

/// A few rows in a list, like the Queue sheet draws them. A removed row
/// leaves the list, which a dismissed row has to do. Every tap and removal is
/// written to [events] as `tap:<id>` and `remove:<id>`.
class _Rows extends StatefulWidget {
  const _Rows({
    required this.tracks,
    required this.events,
    this.fixed = const {},
    this.highlighted = -1,
  });

  final List<TrackModel> tracks;
  final List<String> events;

  /// Ids of rows that repeat a queued song: no remove button, no swipe.
  final Set<int> fixed;
  final int highlighted;

  @override
  State<_Rows> createState() => _RowsState();
}

class _RowsState extends State<_Rows> {
  late final List<TrackModel> _tracks = [...widget.tracks];

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        for (final t in _tracks)
          QueueRow(
            key: ValueKey(t.id),
            track: t,
            thumbnailUrl: 'http://x/cover/${t.id}',
            highlight: t.id == widget.highlighted,
            onTap: () => widget.events.add('tap:${t.id}'),
            onRemove: widget.fixed.contains(t.id)
                ? null
                : () {
                    widget.events.add('remove:${t.id}');
                    setState(() => _tracks.removeWhere((x) => x.id == t.id));
                  },
          ),
      ],
    );
  }
}

Future<List<String>> _show(
  WidgetTester tester,
  List<TrackModel> tracks, {
  double textScale = 1.0,
  Set<int> fixed = const {},
  int highlighted = -1,
  TextDirection? direction,
}) async {
  setPhone(tester, textScale: textScale);
  final events = <String>[];
  Widget body = _Rows(
    tracks: tracks,
    events: events,
    fixed: fixed,
    highlighted: highlighted,
  );
  if (direction != null) {
    body = Directionality(textDirection: direction, child: body);
  }
  await tester.pumpWidget(host(Scaffold(body: body)));
  await settleScreen(tester, rounds: 2);
  return events;
}

Finder _remove(int id) => find.byKey(Key('queue-remove-$id'));
Finder _length(int id) => find.byKey(Key('queue-length-$id'));
Finder _rowOf(int id) =>
    find.byWidgetPredicate((w) => w is QueueRow && w.track.id == id);

/// The round fill behind the cross.
Finder _circle(int id) =>
    find.descendant(of: _remove(id), matching: find.byType(DecoratedBox));

void main() {
  final c = TempoTokens.colors;
  const t = TempoTokens.type;

  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('the song', () {
    testWidgets('shows title, artist and the length as m:ss', (tester) async {
      await _show(tester, [
        track(1, title: 'Song 1', artist: 'Artist 1', duration: 180),
        track(2, title: 'Song 2', artist: 'Artist 2', duration: 302),
      ]);
      expect(find.text('Song 1'), findsOneWidget);
      expect(find.text('Artist 1'), findsOneWidget);
      expect(tester.widget<Text>(_length(1)).data, '3:00');
      expect(find.text('Song 2'), findsOneWidget);
      expect(find.text('Artist 2'), findsOneWidget);
      expect(tester.widget<Text>(_length(2)).data, '5:02');
    });

    testWidgets('a song over an hour reads h:mm:ss', (tester) async {
      await _show(tester, [track(1, duration: 3723)]);
      expect(tester.widget<Text>(_length(1)).data, '1:02:03');
    });

    testWidgets('no length text when the duration is 0 or less', (
      tester,
    ) async {
      await _show(tester, [
        track(1, duration: 0),
        track(2, duration: -5),
        track(3, duration: 200),
      ]);
      expect(_length(1), findsNothing);
      expect(_length(2), findsNothing);
      expect(_length(3), findsOneWidget);
      expect(find.text('0:00'), findsNothing);
      expect(find.text('0:-5'), findsNothing);
      // Titles and the remove buttons are still there.
      expect(find.text('Track 1'), findsOneWidget);
      expect(_remove(1), findsOneWidget);
    });

    testWidgets('title and artist are one line, text colours from the theme', (
      tester,
    ) async {
      await _show(tester, [track(1, title: 'Song', artist: 'Artist')]);
      final title = tester.widget<Text>(find.text('Song'));
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      expect(title.style!.color, c.text);
      expect(title.style!.fontSize, t.titleSmall.fontSize);
      expect(title.style!.fontWeight, t.titleSmall.fontWeight);
      final artist = tester.widget<Text>(find.text('Artist'));
      expect(artist.maxLines, 1);
      expect(artist.overflow, TextOverflow.ellipsis);
      expect(artist.style!.color, c.textSecondary);
      expect(artist.style!.fontSize, t.bodySmall.fontSize);
    });

    testWidgets('the length is small, tertiary, tabular and right aligned', (
      tester,
    ) async {
      await _show(tester, [track(1)]);
      final length = tester.widget<Text>(_length(1));
      expect(length.style!.color, c.textTertiary);
      expect(length.style!.fontSize, t.bodySmall.fontSize);
      expect(
        length.style!.fontFeatures,
        contains(FontFeature.tabularFigures()),
      );
      expect(length.textAlign, TextAlign.end);
      expect(length.maxLines, 1);
    });

    testWidgets('the length sits before the remove button, on the right', (
      tester,
    ) async {
      await _show(tester, [track(1)]);
      final length = tester.getRect(_length(1));
      final button = tester.getRect(_remove(1));
      expect(length.right, lessThanOrEqualTo(button.left));
      expect(
        length.left,
        greaterThan(tester.getRect(find.text('Track 1')).left),
      );
      expect(
        tester.getCenter(_length(1)).dy,
        closeTo(tester.getCenter(_remove(1)).dy, 1),
      );
    });

    testWidgets('the cover is 44 dp', (tester) async {
      await _show(tester, [track(1)]);
      expect(TempoTokens.size.queueCover, 44);
      expect(tester.getSize(find.byType(TempoCover)), const Size(44, 44));
    });

    testWidgets('the row is at least 60 dp tall and sits on the gutter', (
      tester,
    ) async {
      await _show(tester, [track(1)]);
      expect(tester.getSize(_rowOf(1)).height, greaterThanOrEqualTo(60));
      expect(
        tester.getTopLeft(find.byType(TempoCover)).dx,
        TempoTokens.size.gutter,
      );
      // The cover is 12 dp from the text.
      expect(
        tester.getTopLeft(find.text('Track 1')).dx -
            tester.getTopRight(find.byType(TempoCover)).dx,
        TempoTokens.space.sm,
      );
    });

    testWidgets('no grip icon, the cross replaces it', (tester) async {
      await _show(tester, [track(1), track(2)]);
      expect(find.byIcon(Icons.drag_indicator_rounded), findsNothing);
      expect(find.byIcon(Icons.close_rounded), findsNWidgets(2));
    });
  });

  group('the remove button', () {
    testWidgets('is a 44 dp or larger target with a 44 dp round fill', (
      tester,
    ) async {
      await _show(tester, [track(1)]);
      final size = tester.getSize(_remove(1));
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
      expect(tester.getSize(_circle(1)), const Size(44, 44));
      final fill =
          tester.widget<DecoratedBox>(_circle(1)).decoration as BoxDecoration;
      expect(fill.color, c.hairline);
      expect(fill.shape, BoxShape.circle);
    });

    testWidgets('holds a 22 dp close icon in secondary text colour', (
      tester,
    ) async {
      await _show(tester, [track(1)]);
      final icon = tester.widget<Icon>(
        find.descendant(
          of: _remove(1),
          matching: find.byIcon(Icons.close_rounded),
        ),
      );
      expect(icon.size, 22);
      expect(icon.color, c.textSecondary);
    });

    testWidgets('tapping it removes the song and does not tap the row', (
      tester,
    ) async {
      final events = await _show(tester, [track(1), track(2)]);
      await tester.tap(_remove(2));
      await tester.pump();
      expect(events, ['remove:2']);
      await tester.pumpAndSettle();
      expect(find.text('Track 2'), findsNothing);
      expect(find.text('Track 1'), findsOneWidget);
    });

    testWidgets('a tap at the edge of the button still only removes', (
      tester,
    ) async {
      final events = await _show(tester, [track(1)]);
      final box = tester.getRect(_remove(1));
      await tester.tapAt(box.topLeft + const Offset(2, 2));
      await tester.pump();
      expect(events, ['remove:1']);
    });

    testWidgets('asks for no confirmation: one tap, one removal', (
      tester,
    ) async {
      final events = await _show(tester, [track(1)]);
      await tester.tap(_remove(1));
      await tester.pumpAndSettle();
      expect(events, ['remove:1']);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('tapping the row', () {
    testWidgets('on the title, the cover or the length jumps to the song', (
      tester,
    ) async {
      final events = await _show(tester, [track(1)]);
      await tester.tap(find.text('Track 1'));
      await tester.tap(find.byType(TempoCover));
      await tester.tap(_length(1));
      await tester.pump();
      expect(events, ['tap:1', 'tap:1', 'tap:1']);
    });

    testWidgets('on a row that cannot be removed also jumps', (tester) async {
      final events = await _show(tester, [track(1)], fixed: {1});
      await tester.tap(find.text('Track 1'));
      await tester.pump();
      expect(events, ['tap:1']);
    });
  });

  group('swipe to remove', () {
    testWidgets('a swipe left removes the song once and does not tap', (
      tester,
    ) async {
      final events = await _show(tester, [track(1), track(2)]);
      await tester.drag(find.text('Track 2'), const Offset(-500, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(events, ['remove:2']);
      expect(find.text('Track 2'), findsNothing);
    });

    testWidgets('a swipe right does nothing', (tester) async {
      final events = await _show(tester, [track(1)]);
      await tester.drag(find.text('Track 1'), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(events, isEmpty);
      expect(find.text('Track 1'), findsOneWidget);
    });

    testWidgets('the swipe is a Dismissible keyed by the song', (tester) async {
      await _show(tester, [track(7)]);
      final d = tester.widget<Dismissible>(find.byType(Dismissible));
      expect(d.key, const ValueKey('queue_7'));
      expect(d.direction, DismissDirection.endToStart);
    });

    testWidgets('mid swipe the row shows Remove on the danger colour', (
      tester,
    ) async {
      await _show(tester, [track(1), track(2)]);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Track 2')),
      );
      // The first move only passes the touch slop; the second is the drag.
      await gesture.moveBy(const Offset(-40, 0));
      await gesture.moveBy(const Offset(-150, 0));
      await tester.pump();
      expect(find.text('Remove'), findsOneWidget);
      final bg = tester.widget<ColoredBox>(
        find.byKey(const Key('queue-remove-bg')),
      );
      expect(bg.color, c.danger);
      expect(
        find.descendant(
          of: find.byKey(const Key('queue-remove-bg')),
          matching: find.byIcon(Icons.delete_rounded),
        ),
        findsOneWidget,
      );
      await gesture.up();
    });

    testWidgets('a highlighted row swipes away too', (tester) async {
      final events = await _show(tester, [track(1), track(2)], highlighted: 1);
      await tester.drag(find.text('Track 1'), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(events, ['remove:1']);
    });
  });

  group('a row that cannot be removed', () {
    testWidgets('has no remove button, no cross and no swipe', (tester) async {
      final events = await _show(tester, [track(1), track(2)], fixed: {1});
      expect(_remove(1), findsNothing);
      expect(_remove(2), findsOneWidget);
      expect(
        find.descendant(of: _rowOf(1), matching: find.byType(Dismissible)),
        findsNothing,
      );
      expect(
        find.descendant(of: _rowOf(2), matching: find.byType(Dismissible)),
        findsOneWidget,
      );
      await tester.drag(find.text('Track 1'), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(events, isEmpty);
      expect(find.text('Track 1'), findsOneWidget);
    });

    testWidgets(
      'keeps the text and the length where a removable row has them',
      (tester) async {
        await _show(tester, [track(1), track(2)], fixed: {1});
        expect(
          tester.getTopRight(_length(1)).dx,
          closeTo(tester.getTopRight(_length(2)).dx, 0.01),
        );
        expect(
          tester.getTopLeft(find.text('Track 1')).dx,
          tester.getTopLeft(find.text('Track 2')).dx,
        );
        expect(
          tester.getSize(_rowOf(1)).height,
          tester.getSize(_rowOf(2)).height,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('the next song', () {
    testWidgets('sits in a tinted card with a card radius', (tester) async {
      await _show(tester, [track(1), track(2)], highlighted: 1);
      final card = find.byKey(const Key('queue-next-highlight'));
      expect(card, findsOneWidget);
      final accent = tester.element(card).accent.color;
      final deco =
          tester.widget<DecoratedBox>(card).decoration as BoxDecoration;
      expect(
        deco.color,
        Color.alphaBlend(
          accent.withValues(alpha: TempoTokens.wash.tintSoft),
          c.surface1,
        ),
      );
      expect(deco.borderRadius, TempoTokens.radius.cardAll);
    });

    testWidgets('is inset 12 dp across and 4 dp down from the row', (
      tester,
    ) async {
      await _show(tester, [track(1)], highlighted: 1);
      final row = tester.getRect(_rowOf(1));
      final card = tester.getRect(
        find.byKey(const Key('queue-next-highlight')),
      );
      expect(card.left - row.left, TempoTokens.space.sm);
      expect(row.right - card.right, TempoTokens.space.sm);
      expect(card.top - row.top, TempoTokens.space.xxs);
      expect(row.bottom - card.bottom, TempoTokens.space.xxs);
    });

    testWidgets('only the highlighted row has the card', (tester) async {
      await _show(tester, [track(1), track(2)], highlighted: 2);
      expect(find.byKey(const Key('queue-next-highlight')), findsOneWidget);
      expect(
        find.descendant(
          of: _rowOf(1),
          matching: find.byKey(const Key('queue-next-highlight')),
        ),
        findsNothing,
      );
    });

    testWidgets('keeps its length readable on the tint', (tester) async {
      await _show(tester, [track(1)], highlighted: 1);
      final length = tester.widget<Text>(_length(1));
      final accent = tester.element(_length(1)).accent.color;
      final fill = Color.alphaBlend(
        accent.withValues(alpha: TempoTokens.wash.tintSoft),
        c.surface1,
      );
      double contrast(Color a, Color b) {
        final hi = a.computeLuminance(), lo = b.computeLuminance();
        final (l, d) = hi >= lo ? (hi, lo) : (lo, hi);
        return (l + 0.05) / (d + 0.05);
      }

      // The length on the tint is at least as legible as the tertiary grey
      // is on the plain sheet.
      expect(
        contrast(length.style!.color!, fill),
        greaterThanOrEqualTo(contrast(c.textTertiary, c.surface1)),
      );
    });
  });

  group('layout', () {
    final awkward = <String, String>{
      'long': Edge.longTitle,
      'arabic': Edge.arabic,
      'hebrew': Edge.hebrew,
      'japanese': Edge.japanese,
      'emoji': Edge.emoji,
      'mixed': Edge.mixed,
    };

    for (final entry in awkward.entries) {
      testWidgets('${entry.key} text at 1.3x scale does not overflow', (
        tester,
      ) async {
        await _show(
          tester,
          [
            track(
              1,
              title: entry.value,
              artist: Edge.longArtist,
              duration: 3723,
            ),
            track(2, title: entry.value, artist: entry.value, duration: 61),
          ],
          textScale: 1.3,
          fixed: {2},
          highlighted: 1,
        );
        expect(tester.takeException(), isNull);
        for (final id in [1, 2]) {
          final row = tester.getRect(_rowOf(id));
          expect(row.height, greaterThanOrEqualTo(60));
          expect(row.right, lessThanOrEqualTo(360));
          expect(tester.getRect(_length(id)).right, lessThanOrEqualTo(360));
          expect(tester.getSize(find.byType(TempoCover).at(id - 1)).width, 44);
        }
        final button = tester.getRect(_remove(1));
        expect(button.right, lessThanOrEqualTo(360));
        expect(button.width, greaterThanOrEqualTo(44));
        expect(button.height, greaterThanOrEqualTo(44));
      });
    }

    testWidgets('the row grows with the text, it does not clip', (
      tester,
    ) async {
      await _show(tester, [track(1)], textScale: 2.0);
      final row = tester.getRect(_rowOf(1));
      final title = tester.getRect(find.text('Track 1'));
      final artist = tester.getRect(find.text('Artist'));
      expect(row.height, greaterThanOrEqualTo(60));
      expect(title.top, greaterThanOrEqualTo(row.top));
      expect(artist.bottom, lessThanOrEqualTo(row.bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('right to left: the button moves to the left, no overflow', (
      tester,
    ) async {
      await _show(
        tester,
        [track(1, title: Edge.arabic, artist: Edge.hebrew)],
        textScale: 1.3,
        direction: TextDirection.rtl,
      );
      expect(tester.takeException(), isNull);
      expect(tester.getRect(_remove(1)).left, TempoTokens.size.gutter);
      expect(tester.getRect(_length(1)).left, greaterThan(16));
      expect(
        tester.getRect(_length(1)).left,
        greaterThanOrEqualTo(tester.getRect(_remove(1)).right),
      );
      expect(tester.getRect(find.byType(TempoCover)).right, 360 - 16);
    });
  });

  group('semantics', () {
    testWidgets('the row is a button named title, artist', (tester) async {
      final handle = tester.ensureSemantics();
      final events = await _show(tester, [track(1)]);
      final node = tester.getSemantics(
        find.bySemanticsLabel('Track 1, Artist'),
      );
      final data = node.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      tester.semantics.performAction(
        find.semantics.byLabel('Track 1, Artist'),
        SemanticsAction.tap,
      );
      expect(events, ['tap:1']);
      handle.dispose();
    });

    testWidgets('the remove button is its own button with its own label', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final events = await _show(tester, [track(1)]);
      final node = tester.getSemantics(
        find.bySemanticsLabel('Remove Track 1 from the queue'),
      );
      final data = node.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      tester.semantics.performAction(
        find.semantics.byLabel('Remove Track 1 from the queue'),
        SemanticsAction.tap,
      );
      await tester.pump();
      expect(events, ['remove:1']);
      handle.dispose();
    });

    testWidgets('a row that cannot be removed has no remove label', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _show(tester, [track(1)], fixed: {1});
      expect(
        find.bySemanticsLabel('Remove Track 1 from the queue'),
        findsNothing,
      );
      expect(find.bySemanticsLabel('Track 1, Artist'), findsOneWidget);
      handle.dispose();
    });
  });
}
