import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/theme/tokens.dart';
import 'package:tempo/src/views/assistant/chat_card_parts.dart';
import 'package:tempo/src/views/assistant/chat_cards.dart';
import 'package:tempo/src/views/assistant/chat_choice_cards.dart';

import '../assistant/ui_support.dart';
import '../support/screen_harness.dart';

/// The cards under an assistant reply, shown one at a time on a 360 px phone.

class _Plays {
  final calls = <({List<AssistantCard> cards, int index})>[];

  void call(List<AssistantCard> cards, int index) =>
      calls.add((cards: cards, index: index));

  List<int> ids(int call) => [for (final c in calls[call].cards) c.id];
}

AssistantCard _song(
  int id, {
  String? title,
  String artist = 'Artist',
  String album = 'Album',
  int? year,
  int? seconds = 200,
}) => AssistantCard(
  id: id,
  title: title ?? 'Song $id',
  artist: artist,
  album: album,
  year: year,
  seconds: seconds,
);

CardsBlock _results(List<AssistantCard> items, {int? total}) => CardsBlock(
  kind: CardsKind.results,
  items: items,
  total: total ?? items.length,
);

CardsBlock _played(List<AssistantCard> items) =>
    CardsBlock(kind: CardsKind.played, items: items, total: items.length);

Future<void> _show(
  WidgetTester tester,
  AssistantUi ui,
  Widget child, {
  FakeHandler? handler,
  double textScale = 1.0,
}) => showAssistant(
  tester,
  ui,
  Scaffold(
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: child,
    ),
  ),
  handler: handler,
  textScale: textScale,
);

/// The size of the widget with [key].
Size _size(WidgetTester tester, String key) =>
    tester.getSize(find.byKey(Key(key)));

void _expectTappable(WidgetTester tester, String key) {
  final size = _size(tester, key);
  expect(size.height, greaterThanOrEqualTo(44), reason: '$key is too short');
  expect(size.width, greaterThanOrEqualTo(44), reason: '$key is too narrow');
}

Color? _colourOf(WidgetTester tester, String text) =>
    tester.widget<Text>(find.text(text).first).style?.color;

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  late AssistantUi ui;
  late _Plays plays;

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
    ui = AssistantUi();
    plays = _Plays();
  });
  tearDown(() => ui.dispose());

  final colors = TempoTokens.colors;

  group('songs and albums', () {
    testWidgets('a song row plays that song and what follows it', (
      tester,
    ) async {
      final items = [
        _song(1, album: 'A'),
        _song(2, album: 'B'),
        _song(3, album: 'C'),
      ];
      await _show(
        tester,
        ui,
        CardsBlockView(block: _results(items), onPlay: plays.call),
      );
      await tester.tap(find.byKey(const Key('track-card-2')));
      await tester.tap(find.byKey(const Key('track-play-2')));
      expect(plays.calls, hasLength(2));
      for (var i = 0; i < 2; i++) {
        expect(plays.ids(i), [1, 2, 3]);
        expect(plays.calls[i].index, 1);
      }
    });

    testWidgets('an album card plays its own songs from the start', (
      tester,
    ) async {
      final items = [
        _song(1, album: 'Kind of Blue'),
        _song(2, album: 'Kind of Blue'),
        _song(3, album: 'Kind of Blue'),
        _song(4, album: 'Other'),
      ];
      await _show(
        tester,
        ui,
        CardsBlockView(block: _results(items), onPlay: plays.call),
      );
      await tester.tap(find.byKey(const Key('album-card-0')));
      await tester.tap(find.byKey(const Key('album-play-0')));
      expect(plays.calls, hasLength(2));
      for (var i = 0; i < 2; i++) {
        expect(plays.ids(i), [1, 2, 3]);
        expect(plays.calls[i].index, 0);
      }
      // The single song after the album plays from its own place.
      await tester.tap(find.byKey(const Key('track-card-4')));
      expect(plays.ids(2), [1, 2, 3, 4]);
      expect(plays.calls[2].index, 3);
    });

    testWidgets('an album card says its year and how many songs', (
      tester,
    ) async {
      final items = [
        _song(1, album: 'With year', year: 1959),
        _song(2, album: 'With year', year: 1959),
        _song(3, album: 'No year'),
        _song(4, album: 'No year'),
        _song(5, album: 'No year'),
      ];
      await _show(
        tester,
        ui,
        CardsBlockView(block: _results(items), onPlay: plays.call),
      );
      expect(find.text('With year'), findsOneWidget);
      expect(find.text('1959 · 2 songs'), findsOneWidget);
      expect(find.text('3 songs'), findsOneWidget);
    });

    testWidgets('a song row says artist and album', (tester) async {
      await _show(
        tester,
        ui,
        CardsBlockView(
          block: _results([_song(1, artist: 'Ana', album: 'Rain')]),
          onPlay: plays.call,
        ),
      );
      expect(find.text('Song 1'), findsOneWidget);
      expect(find.text('Ana · Rain'), findsOneWidget);
      expect(
        tester.getSemantics(find.byKey(const Key('track-card-1'))).label,
        'Play Song 1 by Ana',
      );
    });

    testWidgets('Play all plays everything shown from the start', (
      tester,
    ) async {
      final items = [
        _song(1, album: 'A'),
        _song(2, album: 'A'),
        _song(3, album: 'B'),
      ];
      await _show(
        tester,
        ui,
        CardsBlockView(block: _results(items), onPlay: plays.call),
      );
      await tester.tap(find.text('Play all'));
      expect(plays.ids(0), [1, 2, 3]);
      expect(plays.calls.single.index, 0);
    });

    testWidgets('Shuffle plays the same songs, in any order', (tester) async {
      final items = [for (var i = 1; i <= 8; i++) _song(i, album: 'Album $i')];
      await _show(
        tester,
        ui,
        CardsBlockView(block: _results(items), onPlay: plays.call),
      );
      await tester.tap(find.text('Shuffle'));
      final call = plays.calls.single;
      expect(call.cards, hasLength(8));
      expect(call.cards, unorderedEquals(items));
      expect(call.index, 0);
      expect(
        [for (final c in items) c.id],
        [1, 2, 3, 4, 5, 6, 7, 8],
        reason: 'the reply itself keeps its order',
      );
    });

    testWidgets('one song has Play all and no Shuffle', (tester) async {
      await _show(
        tester,
        ui,
        CardsBlockView(block: _results([_song(1)]), onPlay: plays.call),
      );
      expect(find.text('Play all'), findsOneWidget);
      expect(find.text('Shuffle'), findsNothing);
    });

    testWidgets(
      'there is no Save, as the add to playlist sheet takes one song',
      (tester) async {
        await _show(
          tester,
          ui,
          CardsBlockView(
            block: _results([_song(1), _song(2, album: 'B')]),
            onPlay: plays.call,
          ),
        );
        expect(find.text('Save'), findsNothing);
      },
    );

    testWidgets('a long list says how many are not shown, in readable grey', (
      tester,
    ) async {
      await _show(
        tester,
        ui,
        CardsBlockView(
          block: _results([_song(1), _song(2, album: 'B')], total: 12),
          onPlay: plays.call,
        ),
      );
      expect(find.text('Showing 2 of 12'), findsOneWidget);
      expect(_colourOf(tester, 'Showing 2 of 12'), colors.textSecondary);
    });

    testWidgets('the grey on a row is the readable grey', (tester) async {
      await _show(
        tester,
        ui,
        CardsBlockView(
          block: _results([
            _song(1, artist: 'Ana', album: 'Rain'),
            _song(2, album: 'Kind'),
            _song(3, album: 'Kind', year: 1999),
          ]),
          onPlay: plays.call,
        ),
      );
      expect(_colourOf(tester, 'Ana · Rain'), colors.textSecondary);
      expect(_colourOf(tester, '1999 · 2 songs'), colors.textSecondary);
    });

    testWidgets('a played block shows the same way as a found one', (
      tester,
    ) async {
      await _show(
        tester,
        ui,
        CardsBlockView(block: _played([_song(1)]), onPlay: plays.call),
      );
      expect(find.byKey(const Key('track-card-1')), findsOneWidget);
    });

    testWidgets('every button is at least 44 px', (tester) async {
      final items = [
        _song(1, album: 'Kind'),
        _song(2, album: 'Kind'),
        _song(3, album: 'Other'),
      ];
      await _show(
        tester,
        ui,
        CardsBlockView(block: _results(items), onPlay: plays.call),
      );
      for (final key in [
        'track-card-3',
        'track-play-3',
        'album-card-0',
        'album-play-0',
        'cards-play-all',
        'cards-shuffle',
      ]) {
        _expectTappable(tester, key);
      }
      expect(_size(tester, 'cards-play-all').height, 44);
      expect(_size(tester, 'track-play-3'), const Size(44, 44));
      expect(_size(tester, 'album-play-0'), const Size(44, 44));
      expect(_size(tester, 'album-card-0').width, 112);
    });

    testWidgets('long names fit a 360 px phone at a large text size', (
      tester,
    ) async {
      final items = [
        _song(1, title: Edge.longTitle, artist: Edge.longArtist, album: 'A'),
        _song(2, album: Edge.longTitle, artist: Edge.longArtist),
        _song(3, album: Edge.longTitle, artist: Edge.longArtist),
        _song(4, title: Edge.japanese, album: Edge.arabic),
      ];
      await _show(
        tester,
        ui,
        CardsBlockView(block: _results(items, total: 30), onPlay: plays.call),
        textScale: 1.5,
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byKey(const Key('cards-play-all'))).width,
        lessThanOrEqualTo(328),
      );
    });
  });

  group('music started', () {
    const undoLabel = 'Replaced your queue with 12 songs';

    ActionNote note({
      String id = 'a1',
      String label = undoLabel,
      bool ok = true,
      bool undone = false,
    }) => ActionNote(actionId: id, label: label, ok: ok, undone: undone);

    Widget card({
      List<ActionNote>? notes,
      String? undoable = 'a1',
      List<String>? undos,
    }) => NowPlayingCard(
      block: _played([
        _song(1, title: 'Munbe Vaa', artist: 'Rahman', album: 'Silunu'),
        _song(2, album: 'Silunu'),
      ]),
      notes: notes ?? [note()],
      undoableId: undoable,
      onUndo: (id) => undos?.add(id),
      onPlay: plays.call,
    );

    testWidgets('shows the song, who plays it and where from', (tester) async {
      await _show(tester, ui, card());
      expect(find.text('Munbe Vaa'), findsOneWidget);
      expect(find.text('Rahman · Silunu'), findsOneWidget);
      expect(find.byKey(const Key('now-playing-card')), findsOneWidget);
      expect(
        _size(tester, 'now-playing-card').height,
        greaterThanOrEqualTo(64 + 24),
      );
    });

    testWidgets('says what was done, and Undo takes it back', (tester) async {
      final undos = <String>[];
      await _show(tester, ui, card(undos: undos));
      expect(find.text(undoLabel), findsOneWidget);
      expect(find.byKey(const Key('assistant-undo')), findsOneWidget);
      await tester.tap(find.byKey(const Key('assistant-undo')));
      expect(undos, ['a1']);
    });

    testWidgets('Undo is only on the note that can be undone', (tester) async {
      await _show(tester, ui, card(undoable: 'a2'));
      expect(find.text(undoLabel), findsOneWidget);
      expect(find.byKey(const Key('assistant-undo')), findsNothing);
    });

    testWidgets('after Undo the card says Undone instead of the words', (
      tester,
    ) async {
      await _show(tester, ui, card(notes: [note(undone: true)]));
      expect(find.text('Undone'), findsOneWidget);
      expect(find.text(undoLabel), findsNothing);
      expect(find.byKey(const Key('assistant-undo')), findsNothing);
    });

    testWidgets('the latest note with words is the one shown', (tester) async {
      await _show(
        tester,
        ui,
        card(
          notes: [
            note(id: 'a1', label: 'Playing Munbe Vaa'),
            note(id: 'a2', label: undoLabel),
            note(id: 'a3', label: ''),
          ],
          undoable: 'a2',
        ),
      );
      expect(find.text(undoLabel), findsOneWidget);
      expect(find.text('Playing Munbe Vaa'), findsNothing);
      expect(find.byKey(const Key('assistant-undo')), findsOneWidget);
    });

    testWidgets('with no notes there is no footer', (tester) async {
      await _show(tester, ui, card(notes: const []));
      expect(find.byKey(const Key('np-footer')), findsNothing);
      expect(find.byKey(const Key('assistant-undo')), findsNothing);
    });

    testWidgets('a card for a song that is playing shows live progress', (
      tester,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(1));
      await _show(tester, ui, card(), handler: handler);
      handler.markPlaying(true);
      handler.fakePlayer.positions.add(const Duration(seconds: 45));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('np-progress')), findsOneWidget);
      final line = _size(tester, 'np-progress').width;
      final fill = _size(tester, 'np-progress-fill').width;
      expect(fill / line, closeTo(45 / 180, 0.01));
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    });

    testWidgets('the round button pauses, then plays, the live song', (
      tester,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(1));
      await _show(tester, ui, card(), handler: handler);
      handler.markPlaying(true);
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const Key('np-play')));
      expect(handler.pauses, 1);
      handler.markPlaying(false);
      await tester.pump();
      await tester.pump();
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      await tester.tap(find.byKey(const Key('np-play')));
      expect(handler.plays, 1);
      expect(plays.calls, isEmpty);
    });

    testWidgets('a card for an older song has no progress and plays again', (
      tester,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(9));
      await _show(tester, ui, card(), handler: handler);
      handler.markPlaying(true);
      await tester.pump();
      expect(find.byKey(const Key('np-progress')), findsNothing);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      await tester.tap(find.byKey(const Key('np-play')));
      expect(handler.pauses, 0);
      expect(handler.plays, 0);
      expect(plays.calls, hasLength(1));
      expect(plays.ids(0), [1, 2]);
      expect(plays.calls.single.index, 0);
    });

    testWidgets('the card goes quiet when the song changes', (tester) async {
      final handler = FakeHandler()..nowPlaying(track(1));
      await _show(tester, ui, card(), handler: handler);
      handler.markPlaying(true);
      await tester.pump();
      expect(find.byKey(const Key('np-progress')), findsOneWidget);
      handler.nowPlaying(track(2));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('np-progress')), findsNothing);
    });

    testWidgets('with nothing ever played the button plays the songs', (
      tester,
    ) async {
      await _show(tester, ui, card());
      expect(find.byKey(const Key('np-progress')), findsNothing);
      await tester.tap(find.byKey(const Key('np-play')));
      expect(plays.calls, hasLength(1));
    });

    testWidgets('the buttons are at least 44 px and the words are readable', (
      tester,
    ) async {
      await _show(tester, ui, card());
      _expectTappable(tester, 'np-play');
      _expectTappable(tester, 'assistant-undo');
      expect(_colourOf(tester, undoLabel), isNot(colors.textTertiary));
      expect(_colourOf(tester, 'Rahman · Silunu'), isNot(colors.textTertiary));
    });

    testWidgets('the footer fits a 360 px phone at a large text size', (
      tester,
    ) async {
      await _show(tester, ui, card(), textScale: 1.5);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a reply with no played cards still gets the chip with Undo', (
      tester,
    ) async {
      final undos = <String>[];
      await _show(
        tester,
        ui,
        ActionNotesView(
          notes: [note(label: 'Skipped to the next song')],
          undoableId: 'a1',
          onUndo: undos.add,
        ),
      );
      expect(find.text('Skipped to the next song'), findsOneWidget);
      _expectTappable(tester, 'assistant-undo');
      await tester.tap(find.byKey(const Key('assistant-undo')));
      expect(undos, ['a1']);
    });
  });

  group('asking back', () {
    AssistantChoice choice(
      int id,
      String title,
      String reason, {
      bool album = false,
      List<AssistantCard> tracks = const [],
      String? albumName,
    }) => AssistantChoice(
      card: _song(id, title: title, album: albumName ?? 'Album'),
      reason: reason,
      album: album,
      tracks: tracks,
    );

    ChoicesBlock choices(List<AssistantChoice> items) =>
        ChoicesBlock(question: 'Which one do you mean?', items: items);

    Future<void> showChoices(
      WidgetTester tester,
      List<AssistantChoice> items, {
      VoidCallback? onNone,
      double textScale = 1.0,
    }) => _show(
      tester,
      ui,
      ChoicesBlockView(
        block: choices(items),
        onPlay: plays.call,
        onNone: onNone ?? () {},
      ),
      textScale: textScale,
    );

    testWidgets('one card for each candidate, with its reason', (tester) async {
      await showChoices(tester, [
        choice(1, 'Nenjukkule', 'You played it last'),
        choice(2, 'Vaan', 'Next in your queue'),
      ]);
      expect(find.byKey(const Key('choice-1')), findsOneWidget);
      expect(find.byKey(const Key('choice-2')), findsOneWidget);
      expect(find.text('Nenjukkule'), findsOneWidget);
      expect(find.text('You played it last'), findsOneWidget);
      expect(find.text('Next in your queue'), findsOneWidget);
      expect(_colourOf(tester, 'You played it last'), colors.textSecondary);
    });

    testWidgets('the question is not drawn again, the reply says it', (
      tester,
    ) async {
      await showChoices(tester, [choice(1, 'One', 'You played it last')]);
      expect(find.text('Which one do you mean?'), findsNothing);
    });

    testWidgets('the icon follows the words of the reason', (tester) async {
      await showChoices(tester, [
        choice(1, 'A', 'You played it last'),
        choice(2, 'B', 'Next in your queue'),
        choice(3, 'C', 'You asked for it earlier'),
        choice(4, 'D', 'You mentioned it'),
        choice(5, 'E', 'Same artist'),
      ]);
      IconData? iconIn(int id) => tester
          .widgetList<Icon>(
            find.descendant(
              of: find.byKey(Key('choice-$id')),
              matching: find.byType(Icon),
            ),
          )
          .map((i) => i.icon)
          .firstWhere((i) => i != Icons.play_arrow_rounded, orElse: () => null);
      expect(iconIn(1), Icons.history_rounded);
      expect(iconIn(2), Icons.queue_music_outlined);
      expect(iconIn(3), Icons.chat_bubble_outline_rounded);
      expect(iconIn(4), Icons.chat_bubble_outline_rounded);
      expect(iconIn(5), Icons.music_note_rounded);
    });

    testWidgets('no reason hides the line', (tester) async {
      await showChoices(tester, [choice(1, 'Plain', '')]);
      expect(find.text('Plain'), findsOneWidget);
      final icons = tester
          .widgetList<Icon>(
            find.descendant(
              of: find.byKey(const Key('choice-1')),
              matching: find.byType(Icon),
            ),
          )
          .map((i) => i.icon)
          .toList();
      expect(icons, [Icons.play_arrow_rounded]);
    });

    testWidgets('Play on a candidate plays that song', (tester) async {
      await showChoices(tester, [
        choice(1, 'One', 'You played it last'),
        choice(2, 'Two', 'Next in your queue'),
      ]);
      await tester.tap(find.byKey(const Key('choice-play-2')));
      await tester.tap(find.byKey(const Key('choice-1')));
      expect(plays.calls, hasLength(2));
      expect(plays.ids(0), [2]);
      expect(plays.ids(1), [1]);
      expect(plays.calls.every((c) => c.index == 0), isTrue);
    });

    testWidgets('an album candidate says Album and plays its songs', (
      tester,
    ) async {
      await showChoices(tester, [
        choice(
          7,
          'Kind of Blue',
          '',
          album: true,
          albumName: 'Kind of Blue',
          tracks: [for (var i = 7; i <= 9; i++) _song(i)],
        ),
        choice(1, 'Other', 'You played it last'),
      ]);
      expect(find.text('Kind of Blue'), findsOneWidget);
      expect(find.text('Album · 3 songs'), findsOneWidget);
      await tester.tap(find.byKey(const Key('choice-play-7')));
      expect(plays.ids(0), [7, 8, 9]);
    });

    testWidgets('None of these says so', (tester) async {
      var none = 0;
      await showChoices(tester, [
        choice(1, 'One', 'You played it last'),
      ], onNone: () => none++);
      expect(find.text('None of these'), findsOneWidget);
      await tester.tap(find.byKey(const Key('choices-none')));
      expect(none, 1);
    });

    testWidgets('every tappable is at least 44 px and has a label', (
      tester,
    ) async {
      await showChoices(tester, [
        choice(1, 'One', 'You played it last'),
        choice(2, 'Two', ''),
      ]);
      for (final key in [
        'choice-1',
        'choice-play-1',
        'choice-2',
        'choices-none',
      ]) {
        _expectTappable(tester, key);
      }
      expect(
        tester.getSemantics(find.byKey(const Key('choice-1'))).label,
        'Play One by Artist',
      );
    });

    testWidgets('long titles fit a 360 px phone at a large text size', (
      tester,
    ) async {
      await showChoices(tester, [
        choice(1, Edge.longTitle, Edge.longTitle),
        choice(2, Edge.arabic, Edge.hebrew),
      ], textScale: 1.5);
      expect(tester.takeException(), isNull);
    });
  });

  group('not in the library', () {
    MissingBlock missing({List<AssistantCard>? closest}) => MissingBlock(
      query: 'Kun Faya Kun',
      closest: closest ?? [_song(1, title: 'Roja Roja'), _song(2)],
    );

    final searched = <String>[];
    final liked = <String>[];

    Future<void> showMissing(
      WidgetTester tester,
      MissingBlock block, {
      double textScale = 1.0,
    }) {
      searched.clear();
      liked.clear();
      return _show(
        tester,
        ui,
        MissingBlockView(
          block: block,
          onPlay: plays.call,
          onSearchAll: searched.add,
          onSongsLike: liked.add,
        ),
        textScale: textScale,
      );
    }

    testWidgets('says what is missing and that only owned songs play', (
      tester,
    ) async {
      await showMissing(tester, missing());
      expect(find.byKey(const Key('missing-card')), findsOneWidget);
      expect(find.text('Not in your library'), findsOneWidget);
      const line =
          "Kun Faya Kun isn't in your music. I only play what you own.";
      expect(find.text(line), findsOneWidget);
      expect(_colourOf(tester, line), colors.textSecondary);
      expect(find.byIcon(Icons.search_off_rounded), findsOneWidget);
    });

    testWidgets('lists the closest matches, each with a play button', (
      tester,
    ) async {
      await showMissing(tester, missing());
      expect(find.text('CLOSEST MATCHES'), findsOneWidget);
      expect(find.text('Roja Roja'), findsOneWidget);
      await tester.tap(find.byKey(const Key('track-play-2')));
      await tester.tap(find.byKey(const Key('missing-track-1')));
      expect(plays.calls, hasLength(2));
      expect(plays.ids(0), [1, 2]);
      expect(plays.calls[0].index, 1);
      expect(plays.calls[1].index, 0);
    });

    testWidgets('with no close matches there is no list and no label', (
      tester,
    ) async {
      await showMissing(tester, missing(closest: const []));
      expect(find.text('CLOSEST MATCHES'), findsNothing);
      expect(find.byKey(const Key('missing-card')), findsOneWidget);
      expect(find.text('Search all songs'), findsOneWidget);
    });

    testWidgets('Search all songs and Songs like it carry the query', (
      tester,
    ) async {
      await showMissing(tester, missing());
      await tester.tap(find.byKey(const Key('missing-search-all')));
      await tester.tap(find.byKey(const Key('missing-songs-like')));
      expect(searched, ['Kun Faya Kun']);
      expect(liked, ['Kun Faya Kun']);
      expect(find.byIcon(Icons.auto_awesome_rounded), findsOneWidget);
    });

    testWidgets('every tappable is at least 44 px', (tester) async {
      await showMissing(tester, missing());
      for (final key in [
        'missing-track-1',
        'track-play-1',
        'missing-search-all',
        'missing-songs-like',
      ]) {
        _expectTappable(tester, key);
      }
    });

    testWidgets('fits a 360 px phone at a large text size', (tester) async {
      await showMissing(
        tester,
        MissingBlock(
          query: Edge.longTitle,
          closest: [_song(1, title: Edge.longTitle, artist: Edge.longArtist)],
        ),
        textScale: 1.5,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('a playlist draft', () {
    DraftCard draft({
      String id = 'd1',
      String name = 'Most played Rahman',
      String? description,
      int count = 25,
      int? seconds = 245,
      DraftStatus status = DraftStatus.pending,
      String? error,
      int added = 0,
      List<AssistantCard>? tracks,
    }) => DraftCard(
      draftId: id,
      name: name,
      description: description,
      tracks:
          tracks ??
          [
            for (var i = 1; i <= count; i++)
              _song(i, album: 'Album $i', seconds: seconds),
          ],
      count: count,
      status: status,
      error: error,
      added: added,
    );

    var saves = 0;
    var discards = 0;
    var previews = 0;

    Future<void> showDraft(
      WidgetTester tester,
      DraftCard d, {
      double textScale = 1.0,
    }) {
      saves = discards = previews = 0;
      return _show(
        tester,
        ui,
        DraftCardTile(
          draft: d,
          onSave: () => saves++,
          onDiscard: () => discards++,
          onPlay: () => previews++,
        ),
        textScale: textScale,
      );
    }

    testWidgets('says nothing is saved yet, the name and the size', (
      tester,
    ) async {
      await showDraft(tester, draft());
      expect(find.text('Nothing is saved yet'), findsOneWidget);
      expect(find.text('Most played Rahman'), findsOneWidget);
      expect(find.text('25 songs · 1 h 42 min'), findsOneWidget);
      expect(find.text('Play preview'), findsOneWidget);
      expect(find.text('Show all 25'), findsOneWidget);
      expect(find.text('Save playlist'), findsOneWidget);
      expect(find.text('Discard'), findsOneWidget);
    });

    testWidgets('has no accent border and is surface 2', (tester) async {
      await showDraft(tester, draft());
      final box = tester.widget<DecoratedBox>(
        find.byKey(const Key('draft-card-d1')),
      );
      final decoration = box.decoration as BoxDecoration;
      expect(decoration.border, isNull);
      expect(decoration.color, colors.surface2);
    });

    testWidgets('shows only the count when a song has no length', (
      tester,
    ) async {
      await showDraft(
        tester,
        draft(
          tracks: [_song(1, seconds: 100), _song(2, seconds: null)],
          count: 2,
        ),
      );
      expect(find.text('2 songs'), findsOneWidget);
    });

    testWidgets('shows only the count when the draft carries part of it', (
      tester,
    ) async {
      await showDraft(
        tester,
        draft(tracks: [for (var i = 1; i <= 3; i++) _song(i)], count: 150),
      );
      expect(find.text('150 songs'), findsOneWidget);
    });

    testWidgets('a short draft says minutes only', (tester) async {
      await showDraft(
        tester,
        draft(count: 3, tracks: [for (var i = 1; i <= 3; i++) _song(i)]),
      );
      expect(find.text('3 songs · 10 min'), findsOneWidget);
    });

    testWidgets('the description sits under the name in readable grey', (
      tester,
    ) async {
      await showDraft(tester, draft(description: 'Your most played songs.'));
      expect(find.text('Your most played songs.'), findsOneWidget);
      expect(
        _colourOf(tester, 'Your most played songs.'),
        colors.textSecondary,
      );
    });

    testWidgets('Play preview plays the draft', (tester) async {
      await showDraft(tester, draft());
      await tester.tap(find.byKey(const Key('draft-play-d1')));
      expect(previews, 1);
      expect(saves, 0);
    });

    testWidgets('Save and Discard call out, once each', (tester) async {
      await showDraft(tester, draft());
      await tester.tap(find.byKey(const Key('draft-save-d1')));
      await tester.tap(find.byKey(const Key('draft-discard-d1')));
      expect(saves, 1);
      expect(discards, 1);
    });

    testWidgets('Show all lists every song, and Hide closes the list', (
      tester,
    ) async {
      await showDraft(tester, draft());
      expect(find.byKey(const Key('draft-list-d1')), findsNothing);
      await tester.tap(find.byKey(const Key('draft-show-all-d1')));
      await settleUi(tester);
      expect(find.byKey(const Key('draft-list-d1')), findsOneWidget);
      expect(find.text('Song 1'), findsOneWidget);
      expect(find.text('Artist'), findsWidgets);
      expect(find.text('4:05'), findsWidgets);
      expect(_colourOf(tester, '4:05'), colors.textSecondary);
      expect(find.text('Hide'), findsOneWidget);
      expect(find.text('Show all 25'), findsNothing);
      expect(
        _size(tester, 'draft-list-d1').height,
        lessThanOrEqualTo(48 * 6),
        reason: 'about six rows show, then it scrolls',
      );

      await tester.drag(
        find.byKey(const Key('draft-list-d1')),
        const Offset(0, -3000),
      );
      await settleUi(tester);
      expect(find.text('Song 25'), findsOneWidget);

      await tester.tap(find.byKey(const Key('draft-show-all-d1')));
      await settleUi(tester);
      expect(find.byKey(const Key('draft-list-d1')), findsNothing);
      expect(find.text('Show all 25'), findsOneWidget);
    });

    testWidgets('the mosaic has four distinct covers, or one', (tester) async {
      await showDraft(tester, draft());
      final covers = tester.widgetList<CardCover>(
        find.descendant(
          of: find.byKey(const Key('draft-mosaic-d1')),
          matching: find.byType(CardCover),
        ),
      );
      expect({for (final c in covers) c.trackId}, hasLength(4));
      expect(covers, hasLength(4));
      expect(_size(tester, 'draft-mosaic-d1'), const Size(84, 84));

      await showDraft(tester, draft(count: 1, tracks: [_song(5)]));
      final one = tester.widgetList<CardCover>(
        find.descendant(
          of: find.byKey(const Key('draft-mosaic-d1')),
          matching: find.byType(CardCover),
        ),
      );
      expect(one, hasLength(1));
      expect(_size(tester, 'draft-mosaic-d1'), const Size(84, 84));
    });

    testWidgets('a mosaic of two covers has no empty corner', (tester) async {
      await showDraft(tester, draft(count: 2, tracks: [_song(1), _song(2)]));
      final covers = tester.widgetList<CardCover>(
        find.descendant(
          of: find.byKey(const Key('draft-mosaic-d1')),
          matching: find.byType(CardCover),
        ),
      );
      expect(covers, hasLength(4));
      expect({for (final c in covers) c.trackId}, {1, 2});
    });

    testWidgets('a failed save says why and offers Try again', (tester) async {
      await showDraft(
        tester,
        draft(status: DraftStatus.failed, error: 'The server said no'),
      );
      expect(find.text('The server said no'), findsOneWidget);
      expect(_colourOf(tester, 'The server said no'), colors.danger);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('Save playlist'), findsNothing);
      expect(find.text('Nothing is saved yet'), findsOneWidget);
      await tester.tap(find.byKey(const Key('draft-save-d1')));
      expect(saves, 1);
    });

    testWidgets('saving shows how far it is, with a spinner', (tester) async {
      await showDraft(tester, draft(status: DraftStatus.saving, added: 3));
      expect(find.text('Saving 3 of 25'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('draft-save-d1')), findsNothing);
      expect(find.byKey(const Key('draft-discard-d1')), findsNothing);
      expect(find.text('Nothing is saved yet'), findsNothing);
    });

    testWidgets('saved says so, and can still be played', (tester) async {
      await showDraft(tester, draft(status: DraftStatus.saved));
      expect(find.text('Saved to Playlists'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(find.byKey(const Key('draft-save-d1')), findsNothing);
      expect(find.text('Nothing is saved yet'), findsNothing);
      await tester.tap(find.byKey(const Key('draft-play-d1')));
      expect(previews, 1);
    });

    testWidgets('discarded says Not saved in readable grey', (tester) async {
      await showDraft(tester, draft(status: DraftStatus.discarded));
      expect(find.text('Not saved'), findsOneWidget);
      expect(_colourOf(tester, 'Not saved'), colors.textSecondary);
      expect(find.byKey(const Key('draft-save-d1')), findsNothing);
      expect(find.byKey(const Key('draft-play-d1')), findsNothing);
      expect(find.text('Nothing is saved yet'), findsNothing);
    });

    testWidgets('every button is at least 44 px, Save is full width', (
      tester,
    ) async {
      await showDraft(tester, draft());
      for (final key in [
        'draft-play-d1',
        'draft-show-all-d1',
        'draft-save-d1',
        'draft-discard-d1',
      ]) {
        _expectTappable(tester, key);
      }
      expect(_size(tester, 'draft-play-d1').height, 44);
      expect(_size(tester, 'draft-show-all-d1').height, 44);
      expect(
        _size(tester, 'draft-save-d1').width,
        _size(tester, 'draft-card-d1').width - 28,
      );
    });

    testWidgets('a long name and description fit at a large text size', (
      tester,
    ) async {
      await showDraft(
        tester,
        draft(
          name: Edge.longTitle,
          description: Edge.longArtist,
          status: DraftStatus.failed,
          error: 'Could not save the playlist because ${Edge.longArtist}',
        ),
        textScale: 1.5,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('draft-show-all-d1')));
      await settleUi(tester);
      expect(tester.takeException(), isNull);
    });
  });
}
