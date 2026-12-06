import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/status.dart';
import 'package:tempo/src/assistant/voice_command.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_composer.dart'
    show askAgainLabel;
import 'package:tempo/src/views/assistant/chat_messages.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';
import 'package:tempo/src/views/search.dart';

import '../assistant/support.dart';
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart'
    show
        Edge,
        FakeHandler,
        TestCovers,
        clientTestWidgets,
        loadBundledFonts,
        manyTracks,
        routes,
        setPhone,
        settleScreen,
        track;

const _input = Key('assistant-input');
const _send = Key('assistant-send');
const _mic = Key('assistant-mic');
const _orbInBox = Key('assistant-voice-box');
const _orbInTitle = Key('assistant-voice');
const _stop = Key('assistant-stop');
const _offlinePanel = Key('assistant-offline-banner');
const _limitPanel = Key('assistant-limit-banner');
const _cancelDictation = Key('assistant-dictate-cancel');
const _doneDictation = Key('assistant-dictate-done');

const _calm = 'Something calm for a long drive';

List<AssistantEvent> _reply(
  String text, {
  List<AssistantEvent> before = const [],
  int turns = 1,
}) => [
  const StatusEvent(step: 'thinking', text: 'Thinking'),
  ...before,
  DeltaEvent(text),
  DoneEvent(conversationId: 1, turns: turns),
];

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(_input), text);
  await tester.pump();
}

Future<void> _sendText(WidgetTester tester, String text) async {
  await _type(tester, text);
  await tester.tap(find.byKey(_send));
  await settleUi(tester);
}

/// A line of words drawn as rich text, with the icon in front of it left out.
Finder _words(String text) => find.byWidgetPredicate(
  (w) =>
      w is RichText && w.text.toPlainText(includePlaceholders: false) == text,
);

String _boxText(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(_input)).controller!.text;

bool _boxEnabled(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(_input)).enabled ?? true;

/// A status that says the free answers are used up until [resetAt].
AssistantStatus _usedUp({DateTime? resetAt}) => AssistantStatus(
  enabled: true,
  provider: 'gemini',
  model: 'gemini-3.8-flash',
  health: 'quota_exhausted',
  resetAt: resetAt,
  messagesLeftToday: 0,
  messageChars: 2000,
);

HttpStatusException _quotaError(Duration back) => HttpStatusException(
  429,
  'The free model is used up for today.',
  null,
  'quota_exhausted',
  back,
);

FakeHandler _playing() =>
    FakeHandler()
      ..nowPlaying(track(5, title: 'Nenjukkule', artist: 'A. R. Rahman'));

void main() {
  late AssistantUi ui;
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });
  setUp(() => ui = AssistantUi());
  tearDown(() => ui.dispose());

  Future<void> open(
    WidgetTester tester, {
    VoidCallback? onUseSearch,
    FakeHandler? handler,
    double textScale = 1.0,
  }) => showAssistant(
    tester,
    ui,
    ChatPage(onUseSearch: onUseSearch ?? () {}),
    handler: handler,
    textScale: textScale,
  );

  group('the top of the page', () {
    testWidgets('has the orb, the title and who answers', (tester) async {
      await open(tester);
      expect(find.byKey(_orbInTitle), findsOneWidget);
      expect(find.text('Assistant'), findsOneWidget);
      expect(find.text('Gemini, via your server'), findsOneWidget);
      expect(find.byKey(const Key('assistant-history')), findsOneWidget);
      expect(find.byKey(const Key('assistant-new-chat')), findsNothing);
    });

    testWidgets('names a provider it does not know by its own word', (
      tester,
    ) async {
      ui.backend.statusResult = const AssistantStatus(
        enabled: true,
        provider: 'mistral',
        health: 'ok',
        messagesLeftToday: 10,
        messageChars: 2000,
      );
      await open(tester);
      expect(find.text('Mistral, via your server'), findsOneWidget);
    });

    testWidgets('says only "via your server" when the provider is unknown', (
      tester,
    ) async {
      ui.backend.statusResult = const AssistantStatus(
        enabled: true,
        health: 'ok',
        messagesLeftToday: 10,
        messageChars: 2000,
      );
      await open(tester);
      expect(find.text('Via your server'), findsOneWidget);
    });

    testWidgets('the title orb opens voice mode', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(_orbInTitle));
      await settleUi(tester, rounds: 12);
      expect(find.byType(VoicePage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 31));
    });

    testWidgets('the orb in the box opens voice mode too', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(_orbInBox));
      await settleUi(tester, rounds: 12);
      expect(find.byType(VoicePage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 31));
    });

    testWidgets('both orbs are named "Voice mode" for a screen reader', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      expect(find.bySemanticsLabel('Voice mode'), findsNWidgets(2));
      semantics.dispose();
    });

    testWidgets('the title is a header', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      expect(
        tester.getSemantics(find.text('Assistant')),
        matchesSemantics(isHeader: true, label: 'Assistant'),
      );
      semantics.dispose();
    });

    testWidgets('the sub line says Listening while dictating', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(_mic));
      await settleUi(tester);
      expect(find.text('Listening'), findsOneWidget);
      expect(find.text('Gemini, via your server'), findsNothing);
    });

    testWidgets('asks the server once when it opens, and once more when the '
        'phone is back online', (tester) async {
      await open(tester);
      final first = ui.backend.statusCalls;
      expect(first, greaterThanOrEqualTo(2), reason: 'tab check and recheck');
      ui.network.add(true);
      await settleUi(tester);
      expect(ui.backend.statusCalls, first, reason: 'offline asks nothing');
      ui.network.add(false);
      await settleUi(tester);
      expect(ui.backend.statusCalls, first + 1);
    });
  });

  group('sending', () {
    testWidgets('a typed message is sent and the reply shows as plain text', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply('Here is **bold** and <b>tags</b>.');
      await open(tester);
      await _sendText(tester, 'play jazz');
      expect(ui.backend.requests.single.message, 'play jazz');
      expect(find.text('play jazz'), findsOneWidget);
      expect(find.text('Here is **bold** and <b>tags</b>.'), findsOneWidget);
    });

    testWidgets('the box is emptied once the message is sent', (tester) async {
      ui.backend.script = (_) => _reply('Ok.');
      await open(tester);
      await _sendText(tester, 'hello');
      expect(_boxText(tester), '');
    });

    testWidgets('the send arrow comes in place of the orb once you type', (
      tester,
    ) async {
      await open(tester);
      expect(find.byKey(_send), findsNothing);
      expect(find.byKey(_orbInBox), findsOneWidget);
      expect(find.byKey(_mic), findsOneWidget);
      await _type(tester, '   ');
      expect(find.byKey(_send), findsNothing, reason: 'blank is not text');
      await _type(tester, 'hi');
      expect(find.byKey(_send), findsOneWidget);
      expect(find.byKey(_orbInBox), findsNothing);
      expect(find.byKey(_mic), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.descendant(
                of: find.byKey(_send),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNotNull,
      );
      await _type(tester, '');
      expect(find.byKey(_orbInBox), findsOneWidget);
    });

    testWidgets('the step line shows what the assistant is doing, then goes', (
      tester,
    ) async {
      await open(tester);
      await _sendText(tester, 'find rock');
      ui.backend.last.emit(
        const StatusEvent(
          step: 'tool',
          tool: 'search_library',
          text: 'Searching your library',
        ),
      );
      await settleUi(tester);
      expect(find.text('Searching your library'), findsOneWidget);
      ui.backend.last
        ..emit(const DeltaEvent('Found some.'))
        ..emit(const DoneEvent(conversationId: 1, turns: 1));
      await ui.backend.last.finish();
      await settleUi(tester);
      expect(find.text('Searching your library'), findsNothing);
      expect(find.text('Found some.'), findsOneWidget);
    });

    testWidgets('while a reply is coming the box says so, with only Stop', (
      tester,
    ) async {
      await open(tester);
      await _sendText(tester, 'tell me a story');
      expect(find.text('Working on it'), findsOneWidget);
      expect(find.byKey(_stop), findsOneWidget);
      expect(find.byKey(_mic), findsNothing);
      expect(find.byKey(_orbInBox), findsNothing);
      expect(find.byKey(_send), findsNothing);
    });

    testWidgets('Stop ends a reply that is still coming', (tester) async {
      await open(tester);
      await _sendText(tester, 'tell me a story');
      await tester.tap(find.byKey(_stop));
      await settleUi(tester);
      expect(ui.backend.last.canceled, isTrue);
      expect(find.byKey(_stop), findsNothing);
      expect(find.byKey(_orbInBox), findsOneWidget);
    });

    testWidgets('a half typed message is kept while a reply is coming', (
      tester,
    ) async {
      await open(tester);
      await _sendText(tester, 'tell me a story');
      await _type(tester, 'and then');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await settleUi(tester);
      expect(_boxText(tester), 'and then');
      expect(ui.backend.requests, hasLength(1));
    });

    testWidgets('the box takes no more than the server allows', (tester) async {
      ui.backend.statusResult = const AssistantStatus(
        enabled: true,
        provider: 'gemini',
        health: 'ok',
        messagesLeftToday: 10,
        messageChars: 10,
      );
      await open(tester);
      await _type(tester, 'this is much longer than ten');
      expect(_boxText(tester), hasLength(10));
      expect(find.text('10/10'), findsNothing, reason: 'no counter');
    });

    testWidgets('the hint is the readable grey, not the faint one', (
      tester,
    ) async {
      await open(tester);
      final field = tester.widget<TextField>(find.byKey(_input));
      expect(field.decoration!.hintText, 'Ask for a song, album or playlist');
      expect(
        field.decoration!.hintStyle!.color,
        TempoTokens.colors.textSecondary,
      );
    });
  });

  group('the empty page', () {
    testWidgets('asks what to hear and offers four rows to try', (
      tester,
    ) async {
      await open(tester);
      expect(find.text('What do you want to hear?'), findsOneWidget);
      expect(
        find.text(
          'Ask for songs, albums or playlists. I can play them for you.',
        ),
        findsOneWidget,
      );
      expect(find.text('TRY ASKING'), findsOneWidget);
      const rows = [
        _calm,
        'Queue the rest of this album',
        'Make a playlist from my most played',
        "What's playing?",
      ];
      for (var i = 0; i < rows.length; i++) {
        final row = find.byKey(Key('assistant-example-$i'));
        expect(row, findsOneWidget);
        expect(
          find.descendant(of: row, matching: find.text(rows[i])),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(Icons.arrow_forward_rounded),
          ),
          findsOneWidget,
        );
      }
    });

    testWidgets('a row sends its words and the page gives way to the chat', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply('Sure.');
      await open(tester);
      await tester.tap(find.byKey(const Key('assistant-example-0')));
      await settleUi(tester);
      expect(ui.backend.requests.single.message, _calm);
      expect(find.byKey(const Key('assistant-example-0')), findsNothing);
      expect(find.text('What do you want to hear?'), findsNothing);
    });

    testWidgets('does not name anybody\'s library in the rows', (tester) async {
      await open(tester);
      expect(find.textContaining('Rahman'), findsNothing);
    });

    testWidgets('with a song loaded, a card asks about it', (tester) async {
      ui.backend.script = (_) => _reply('It is a calm one.');
      await open(tester, handler: _playing());
      expect(find.text('Playing now'), findsOneWidget);
      expect(find.text('Ask about Nenjukkule'), findsOneWidget);
      await tester.tap(find.byKey(const Key('assistant-ask-playing')));
      await settleUi(tester);
      expect(
        ui.backend.requests.single.message,
        'Tell me about Nenjukkule by A. R. Rahman',
      );
    });

    testWidgets('with nothing loaded there is no card', (tester) async {
      await open(tester);
      expect(find.text('Playing now'), findsNothing);
      expect(find.byKey(const Key('assistant-ask-playing')), findsNothing);
    });

    testWidgets('says where the question goes: Gemini', (tester) async {
      await open(tester);
      expect(
        _words(
          "Your question goes to Google's Gemini through your server. "
          'Your music and covers never leave it.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('says where the question goes: another provider', (
      tester,
    ) async {
      ui.backend.statusResult = const AssistantStatus(
        enabled: true,
        provider: 'ollama',
        health: 'ok',
        messagesLeftToday: 10,
        messageChars: 2000,
      );
      await open(tester);
      expect(
        _words(
          'Your question goes to Ollama through your server. '
          'Your music and covers never leave it.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('offline: no rows and no card, and the page still reads', (
      tester,
    ) async {
      await open(tester, handler: _playing());
      ui.network.add(true);
      await settleUi(tester);
      expect(find.byKey(const Key('assistant-example-0')), findsNothing);
      expect(find.byKey(const Key('assistant-ask-playing')), findsNothing);
      expect(find.text('What do you want to hear?'), findsOneWidget);
    });

    testWidgets(
      'a microphone notice takes away the card and the privacy line',
      (tester) async {
        ui.micPort
          ..current = MicStatus.denied
          ..answer = MicStatus.denied;
        await open(tester, handler: _playing());
        expect(find.byKey(const Key('assistant-ask-playing')), findsOneWidget);
        await tester.tap(find.byKey(_mic));
        await settleUi(tester);
        expect(find.byKey(const Key('assistant-ask-playing')), findsNothing);
        expect(
          find.textContaining('never leave it', findRichText: true),
          findsNothing,
        );
        expect(find.byKey(const Key('assistant-example-0')), findsOneWidget);
      },
    );

    testWidgets('fits a small phone, scrolling instead of overflowing', (
      tester,
    ) async {
      setPhone(tester, width: 360, height: 640);
      await tester.pumpWidget(
        ui.app(ChatPage(onUseSearch: () {}), handler: _playing()),
      );
      await settleUi(tester);
      expect(tester.takeException(), isNull);
      ui.micPort
        ..current = MicStatus.denied
        ..answer = MicStatus.denied;
      await tester.tap(find.byKey(_mic));
      await settleUi(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('fits a small phone at a large font', (tester) async {
      setPhone(tester, width: 360, height: 640, textScale: 2.0);
      await tester.pumpWidget(
        ui.app(ChatPage(onUseSearch: () {}), handler: _playing()),
      );
      await settleUi(tester);
      expect(tester.takeException(), isNull);
      await tester.drag(
        find.text('What do you want to hear?'),
        const Offset(0, -400),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('cards', () {
    CardsEvent results(List<AssistantCard> items, {int? total}) => CardsEvent(
      kind: CardsKind.results,
      items: items,
      total: total ?? items.length,
    );

    testWidgets('a track card plays that track and what follows it', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply(
        'Found two.',
        before: [
          results([
            card(1, title: 'First', album: 'A'),
            card(2, title: 'Second', album: 'B'),
          ]),
        ],
      );
      await open(tester);
      await _sendText(tester, 'find');
      expect(find.text('First'), findsOneWidget);
      await tester.tap(find.byKey(const Key('track-card-1')));
      await settleUi(tester);
      expect(ui.player.queue.map((t) => t.id), [1, 2]);
      await tester.tap(find.byKey(const Key('track-card-2')));
      await settleUi(tester);
      expect(ui.player.queue.map((t) => t.id), [2]);
    });

    testWidgets('tracks of one album are one album card that plays them all', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply(
        'The album.',
        before: [
          results([
            card(1, album: 'Kind of Blue'),
            card(2, album: 'Kind of Blue'),
            card(3, album: 'Kind of Blue'),
          ]),
        ],
      );
      await open(tester);
      await _sendText(tester, 'miles');
      expect(find.text('Kind of Blue'), findsOneWidget);
      expect(find.text('3 songs'), findsOneWidget);
      await tester.tap(find.byKey(const Key('album-card-0')));
      await settleUi(tester);
      expect(ui.player.queue.map((t) => t.id), [1, 2, 3]);
    });

    testWidgets('what was started and what was found are told apart', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply(
        'Done.',
        before: [
          CardsEvent(
            kind: CardsKind.played,
            items: [card(1, album: 'A')],
            total: 1,
          ),
          results([card(2, album: 'B')]),
        ],
      );
      await open(tester);
      await _sendText(tester, 'go');
      expect(find.byKey(const Key('now-playing-card')), findsOneWidget);
      expect(find.byKey(const Key('track-card-2')), findsOneWidget);
      expect(find.byKey(const Key('track-card-1')), findsNothing);
    });

    testWidgets('a long result list says how many are not shown', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply(
        'Lots.',
        before: [
          results([card(1, album: 'A'), card(2, album: 'B')], total: 12),
        ],
      );
      await open(tester);
      await _sendText(tester, 'lots');
      expect(find.text('Showing 2 of 12'), findsOneWidget);
    });

    testWidgets('a failed start of playback is said, not swallowed', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply(
        'Found.',
        before: [
          results([card(1, album: 'A')]),
        ],
      );
      await open(tester);
      await _sendText(tester, 'find');
      ui.player.failWith = StateError('no audio');
      await tester.tap(find.byKey(const Key('track-card-1')));
      await settleUi(tester);
      expect(find.text("Couldn't play that"), findsOneWidget);
    });
  });

  group('a playlist draft', () {
    ConfirmEvent draft() => ConfirmEvent(
      draftId: 'd1',
      name: 'Rainy Sunday',
      tracks: [for (var i = 1; i <= 8; i++) card(i)],
      count: 8,
    );

    testWidgets('shows the exact name and count, and saves only on the tap', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply('A draft.', before: [draft()]);
      await open(tester);
      await _sendText(tester, 'make a playlist');
      expect(find.text('Rainy Sunday'), findsOneWidget);
      expect(find.textContaining('8 songs'), findsOneWidget);
      expect(ui.playlistLog, isEmpty, reason: 'nothing saved without a tap');
      await tester.tap(find.byKey(const Key('draft-save-d1')));
      await settleUi(tester);
      expect(ui.playlistLog.first, 'POST /playlists');
      expect(ui.playlistLog.where((l) => l.contains('/tracks')), hasLength(8));
      expect(find.text('Saved to Playlists'), findsOneWidget);
      expect(find.byKey(const Key('draft-save-d1')), findsNothing);
    });

    testWidgets('turning it down saves nothing', (tester) async {
      ui.backend.script = (_) => _reply('A draft.', before: [draft()]);
      await open(tester);
      await _sendText(tester, 'make a playlist');
      await tester.tap(find.byKey(const Key('draft-discard-d1')));
      await settleUi(tester);
      expect(ui.playlistLog, isEmpty);
      expect(find.text('Not saved'), findsOneWidget);
    });

    testWidgets('a card can be played before it is saved', (tester) async {
      ui.backend.script = (_) => _reply('A draft.', before: [draft()]);
      await open(tester);
      await _sendText(tester, 'make a playlist');
      await tester.tap(find.byKey(const Key('draft-play-d1')));
      await settleUi(tester);
      expect(ui.player.queue, hasLength(8));
      expect(ui.playlistLog, isEmpty);
    });
  });

  group('actions on the player', () {
    testWidgets('a line says what was done and Undo puts it back', (
      tester,
    ) async {
      ui.player.startWith([
        // Something else was playing.
        card(50).toTrack(),
      ]);
      ui.backend.script = (_) => _reply(
        'Playing it.',
        before: [
          PlayAction('a1', tracks: [card(1), card(2)]),
        ],
      );
      await open(tester);
      await _sendText(tester, 'play some');
      expect(find.text('Playing 2 tracks'), findsOneWidget);
      expect(ui.player.queue.map((t) => t.id), [1, 2]);
      await tester.tap(find.byKey(const Key('assistant-undo')));
      await settleUi(tester);
      expect(ui.player.queue.map((t) => t.id), [50]);
      expect(find.text('Undone'), findsOneWidget);
      expect(find.byKey(const Key('assistant-undo')), findsNothing);
    });

    testWidgets('only the latest action can be undone', (tester) async {
      var n = 0;
      ui.backend.script = (_) {
        n++;
        return _reply(
          'Ok $n.',
          before: [ControlAction('c$n', ControlKind.next)],
          turns: n,
        );
      };
      ui.player.startWith([
        card(1).toTrack(),
        card(2).toTrack(),
        card(3).toTrack(),
      ]);
      await open(tester);
      await _sendText(tester, 'next');
      await _sendText(tester, 'next again');
      expect(find.byKey(const Key('assistant-undo')), findsOneWidget);
    });
  });

  group('a command the server reads', () {
    testWidgets(
      'shows what was heard and what was picked, and Undo takes it back',
      (tester) async {
        ui.player.startWith([card(50).toTrack()]);
        ui.backend.resolver = (_) => songResolution();
        await open(tester);
        await _sendText(tester, 'play munbe vaa');

        expect(ui.backend.requests, isEmpty, reason: 'no assistant');
        expect(find.text('play munbe vaa'), findsOneWidget);
        expect(find.text('Playing Munbe Vaa by A. R. Rahman.'), findsOneWidget);
        expect(find.text('Playing Munbe Vaa'), findsOneWidget);
        expect(ui.player.queue.map((t) => t.id), [7]);

        await tester.tap(find.byKey(const Key('assistant-undo')));
        await settleUi(tester);
        expect(ui.player.queue.map((t) => t.id), [50]);
        expect(find.text('Undone'), findsOneWidget);
        expect(find.byKey(const Key('assistant-undo')), findsNothing);
      },
    );

    testWidgets('a guess says so', (tester) async {
      ui.backend.resolver = (_) =>
          songResolution(confident: false, confidence: 72);
      await open(tester);
      await _sendText(tester, 'play moonbay vaa');

      expect(
        find.text('I think you meant Munbe Vaa by A. R. Rahman. Playing it.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('assistant-undo')), findsOneWidget);
    });

    testWidgets('a like is Undone from the same button', (tester) async {
      ui.player.startWith([card(5, title: 'Munbe Vaa').toTrack()]);
      ui.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.like,
        confident: true,
        confidence: 100,
        name: 'Liked Songs',
        playlistId: 4,
      );
      await open(tester);
      await _sendText(tester, 'like this');

      expect(find.text('Added Munbe Vaa to Liked Songs.'), findsOneWidget);
      expect(ui.playlistLog, ['POST /playlists/4/tracks']);
      await tester.tap(find.byKey(const Key('assistant-undo')));
      await settleUi(tester);
      expect(ui.playlistLog.last, 'DELETE /playlists/4/tracks/5');
      expect(find.text('Undone'), findsOneWidget);
    });

    testWidgets('what is not a command still goes to the assistant', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply('Something calm, then.');
      await open(tester);
      await _sendText(tester, 'something to relax to');

      expect(ui.backend.resolved, ['something to relax to']);
      expect(ui.backend.requests.single.message, 'something to relax to');
      expect(find.text('Something calm, then.'), findsOneWidget);
    });
  });

  group('a slow assistant', () {
    testWidgets('is dropped after ten seconds, with a message and Try again', (
      tester,
    ) async {
      await open(tester);
      await _type(tester, 'something to relax to');
      await tester.tap(find.byKey(_send));
      await tester.pump(const Duration(seconds: 9));
      expect(find.byKey(const Key('assistant-step')), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      await settleUi(tester);

      expect(
        find.text(
          'The assistant is taking too long. Try again, or ask for a song by name.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('assistant-step')), findsNothing);
      expect(find.byKey(const Key('assistant-retry')), findsOneWidget);
      expect(ui.backend.last.canceled, isTrue);
    });
  });

  group('when it cannot answer', () {
    testWidgets('a failed turn says why and can be tried again', (
      tester,
    ) async {
      var tries = 0;
      ui.backend.script = (_) {
        tries++;
        return tries == 1
            ? const [
                ErrorEvent(
                  code: 'internal_error',
                  message: 'Something broke.',
                  retryable: true,
                ),
              ]
            : _reply('Fixed.');
      };
      await open(tester);
      await _sendText(tester, 'hello');
      expect(find.text('Something broke.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('assistant-retry')));
      await settleUi(tester);
      expect(ui.backend.requests, hasLength(2));
      expect(find.text('Fixed.'), findsOneWidget);
    });

    testWidgets('the model not answering says so and offers another try', (
      tester,
    ) async {
      ui.backend.script = (_) => const [
        ErrorEvent(
          code: 'model_unavailable',
          message: 'The model is not answering right now.',
          retryable: true,
        ),
      ];
      await open(tester);
      await _sendText(tester, 'hello');
      expect(
        find.text('The model is not answering right now.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('assistant-retry')), findsOneWidget);
      expect(find.byKey(_offlinePanel), findsNothing);
      expect(find.byKey(_limitPanel), findsNothing);
      expect(_boxEnabled(tester), isTrue);
    });

    testWidgets('a server that answers too slowly is told the same way', (
      tester,
    ) async {
      ui.backend.chatError = ApiTimeoutException(
        Uri.parse('http://tempo.test'),
      );
      await open(tester);
      await _sendText(tester, 'hello');
      expect(
        find.text('The server took too long to answer. Try again.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('assistant-retry')), findsOneWidget);
    });
  });

  group('offline', () {
    testWidgets('a panel above the box, the box shut, the commands kept', (
      tester,
    ) async {
      ui.player.startWith([card(1).toTrack(), card(2).toTrack()]);
      await open(tester);
      ui.network.add(true);
      await settleUi(tester);
      final panel = find.byKey(_offlinePanel);
      expect(panel, findsOneWidget);
      expect(
        find.descendant(
          of: panel,
          matching: find.text(
            "You're offline. The player still takes Pause, Next, Previous "
            'and Shuffle.',
          ),
        ),
        findsOneWidget,
      );
      for (final word in ['Pause', 'Next', 'Previous', 'Shuffle']) {
        expect(
          find.descendant(of: panel, matching: find.text(word)),
          findsOneWidget,
        );
      }
      expect(_boxEnabled(tester), isFalse);
      expect(find.text('Ask again when you are back online'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off_rounded), findsWidgets);
      expect(find.byKey(_mic), findsNothing);
      expect(find.byKey(_orbInBox), findsNothing);
      expect(ui.backend.requests, isEmpty, reason: 'nothing leaves the phone');
    });

    testWidgets('a chip runs on the phone, and the thread says what it did', (
      tester,
    ) async {
      ui.player.startWith([card(1).toTrack(), card(2).toTrack()]);
      await open(tester);
      ui.network.add(true);
      await settleUi(tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(_offlinePanel),
          matching: find.text('Pause'),
        ),
      );
      await settleUi(tester);
      expect(ui.player.calls, contains('pause'));
      expect(find.text('Paused'), findsWidgets);
      expect(ui.backend.requests, isEmpty);
    });

    testWidgets('the panel and the shut box go when the phone is back online', (
      tester,
    ) async {
      await open(tester);
      ui.network.add(true);
      await settleUi(tester);
      ui.network.add(false);
      await settleUi(tester);
      expect(find.byKey(_offlinePanel), findsNothing);
      expect(_boxEnabled(tester), isTrue);
      expect(find.byKey(_mic), findsOneWidget);
    });
  });

  group('the free answers are used up', () {
    testWidgets('a limit the thread already told is not told again', (
      tester,
    ) async {
      ui.backend.chatError = _quotaError(const Duration(hours: 5));
      await open(tester);
      await _sendText(tester, 'play jazz');
      expect(find.byKey(_limitPanel), findsNothing);
      expect(find.byKey(_offlinePanel), findsNothing);
      final askAgain = askAgainLabel(
        tester.element(find.byKey(_input)),
        ui.now,
        ui.now.add(const Duration(hours: 5)),
      );
      expect(find.text(askAgain), findsOneWidget);
      expect(_boxEnabled(tester), isFalse);
      expect(find.byIcon(Icons.hourglass_bottom_rounded), findsWidgets);
      expect(find.byKey(_mic), findsNothing);
      expect(find.byKey(_orbInBox), findsNothing);
    });

    testWidgets('one learned from the server shows a friendly panel at once', (
      tester,
    ) async {
      ui.backend.statusResult = _usedUp(
        resetAt: ui.now.add(const Duration(hours: 5)),
      );
      var searches = 0;
      await open(tester, onUseSearch: () => searches++);
      expect(ui.backend.requests, isEmpty, reason: 'no failed message first');
      final panel = find.byKey(_limitPanel);
      expect(panel, findsOneWidget);
      final resetAt = ui.now.add(const Duration(hours: 5));
      final context = tester.element(panel);
      expect(
        find.descendant(
          of: panel,
          matching: find.text("That's all the free answers for today"),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: panel,
          matching: find.text(
            '${resetSentence(context, ui.now, resetAt)} '
            'Music, search, Pause and Next still work.',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.text(askAgainLabel(context, ui.now, resetAt)),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('assistant-use-search')));
      expect(searches, 1);
    });

    testWidgets('Pause and Next stay in the panel and run on the phone', (
      tester,
    ) async {
      ui.player.startWith([card(1).toTrack(), card(2).toTrack()]);
      ui.backend.statusResult = _usedUp(
        resetAt: ui.now.add(const Duration(hours: 5)),
      );
      await open(tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(_limitPanel),
          matching: find.text('Next'),
        ),
      );
      await settleUi(tester);
      expect(ui.player.calls, contains('next'));
      expect(ui.backend.requests, isEmpty);
    });

    testWidgets('without a time it says later', (tester) async {
      ui.backend.statusResult = _usedUp();
      await open(tester);
      expect(find.text('Ask again later'), findsOneWidget);
      expect(find.textContaining("I'm back later."), findsOneWidget);
    });

    testWidgets('the panel and the shut box go by themselves when the time '
        'comes', (tester) async {
      ui.backend.statusResult = _usedUp(
        resetAt: ui.now.add(const Duration(hours: 2)),
      );
      await open(tester);
      expect(find.byKey(_limitPanel), findsOneWidget);
      ui.backend.statusResult = onStatus();
      ui.backend.script = (_) => _reply('Back again.');
      ui.now = ui.now.add(const Duration(hours: 3));
      await tester.pump(const Duration(hours: 3));
      expect(find.byKey(_limitPanel), findsNothing);
      expect(_boxEnabled(tester), isTrue);
      await _sendText(tester, 'play jazz again');
      expect(find.text('Back again.'), findsOneWidget);
    });

    testWidgets('the thread card is the one place that says it', (
      tester,
    ) async {
      ui.backend.chatError = _quotaError(const Duration(hours: 5));
      await open(tester);
      await _sendText(tester, 'play jazz');
      expect(
        find.text("That's all the free answers for today"),
        findsOneWidget,
      );
    });
  });

  group('a long chat', () {
    testWidgets('suggests starting a new one', (tester) async {
      ui.backend.script = (_) => _reply('Ok.', turns: 12);
      await open(tester);
      await _sendText(tester, 'hello');
      final hint = find.byKey(const Key('assistant-new-chat-hint'));
      expect(hint, findsOneWidget);
      expect(
        find.descendant(
          of: hint,
          matching: find.text(
            'This chat is getting long. A new one gives better answers.',
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(hint);
      await settleUi(tester);
      expect(find.text('Ok.'), findsNothing);
      expect(find.byKey(const Key('assistant-new-chat-hint')), findsNothing);
    });

    testWidgets('the New chat button in the panel starts one as well', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply('Ok.', turns: 12);
      await open(tester);
      await _sendText(tester, 'hello');
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('assistant-new-chat-hint')),
          matching: find.text('New chat'),
        ),
      );
      await settleUi(tester);
      expect(find.text('Ok.'), findsNothing);
    });

    testWidgets('New chat in the header clears the thread', (tester) async {
      ui.backend.script = (_) => _reply('Ok.');
      await open(tester);
      expect(find.byKey(const Key('assistant-new-chat')), findsNothing);
      await _sendText(tester, 'hello');
      await tester.tap(find.byKey(const Key('assistant-new-chat')));
      await settleUi(tester);
      expect(find.text('hello'), findsNothing);
      expect(find.byKey(const Key('assistant-new-chat')), findsNothing);
    });
  });

  group('talking into the box', () {
    Future<void> listen(WidgetTester tester) async {
      await tester.tap(find.byKey(_mic));
      await settleUi(tester);
    }

    LiveWordsBubble bubble(WidgetTester tester) =>
        tester.widget<LiveWordsBubble>(find.byType(LiveWordsBubble));

    testWidgets('your words go big into the page and the box becomes a strip', (
      tester,
    ) async {
      await open(tester);
      await listen(tester);
      expect(find.byKey(_input), findsNothing);
      expect(find.byKey(_cancelDictation), findsOneWidget);
      expect(find.byKey(_doneDictation), findsOneWidget);
      expect(find.byType(LiveWordsBubble), findsOneWidget);
      expect(bubble(tester).listening, isTrue);
      ui.input.partial('play jas');
      await tester.pump();
      expect(bubble(tester).text, 'play jas');
      expect(ui.backend.requests, isEmpty, reason: 'never sent by itself');
    });

    testWidgets('on the empty page only the title stays with the words', (
      tester,
    ) async {
      await open(tester, handler: _playing());
      await listen(tester);
      ui.input.partial('play something calm');
      await tester.pump();
      expect(find.text('What do you want to hear?'), findsOneWidget);
      expect(find.byType(LiveWordsBubble), findsOneWidget);
      expect(find.byKey(const Key('assistant-ask-playing')), findsNothing);
      expect(find.byKey(const Key('assistant-example-0')), findsNothing);
      expect(
        find.textContaining('never leave it', findRichText: true),
        findsNothing,
      );
    });

    testWidgets('in a chat the words are at the bottom of the thread', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply('Ok.');
      await open(tester);
      await _sendText(tester, 'hello');
      await listen(tester);
      ui.input.partial('and then');
      await tester.pump();
      expect(find.text('hello'), findsOneWidget);
      expect(find.text('Ok.'), findsOneWidget);
      expect(bubble(tester).text, 'and then');
      expect(
        tester.getBottomLeft(find.byType(LiveWordsBubble)).dy,
        greaterThan(tester.getBottomLeft(find.text('Ok.')).dy),
      );
    });

    testWidgets('Done stops and puts the words in the box to fix and send', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply('Ok.');
      await open(tester);
      await listen(tester);
      ui.input.partial('play jas');
      await tester.pump();
      ui.input.partial('play jass');
      await tester.pump();
      await tester.tap(find.byKey(_doneDictation));
      await settleUi(tester);
      expect(find.byKey(_cancelDictation), findsNothing);
      expect(find.byType(LiveWordsBubble), findsNothing);
      expect(_boxText(tester), 'play jass');
      expect(ui.backend.requests, isEmpty, reason: 'never sent by itself');
      await tester.enterText(find.byKey(_input), 'play jazz');
      await tester.pump();
      await tester.tap(find.byKey(_send));
      await settleUi(tester);
      expect(ui.backend.requests.single.message, 'play jazz');
    });

    testWidgets('words the phone finishes by itself land in the box too', (
      tester,
    ) async {
      await open(tester);
      await listen(tester);
      ui.input.say('play jass', confidence: 0.2);
      await settleUi(tester);
      expect(find.byKey(_cancelDictation), findsNothing);
      expect(_boxText(tester), 'play jass');
      expect(ui.backend.requests, isEmpty);
    });

    testWidgets('Cancel drops the words and the microphone', (tester) async {
      await open(tester);
      await listen(tester);
      ui.input.partial('play jas');
      await tester.pump();
      await tester.tap(find.byKey(_cancelDictation));
      await settleUi(tester);
      expect(ui.input.cancels, greaterThan(0));
      expect(find.byType(LiveWordsBubble), findsNothing);
      expect(find.byKey(_input), findsOneWidget);
      expect(_boxText(tester), '');
      expect(find.byKey(_mic), findsOneWidget);
    });

    testWidgets('says Music paused only while it is', (tester) async {
      ui.player.startWith([card(1).toTrack(), card(2).toTrack()]);
      final handler = _playing()..markPlaying(true);
      await open(tester, handler: handler);
      await listen(tester);
      expect(find.text('Music paused'), findsOneWidget);
    });

    testWidgets('says nothing about music when none was playing', (
      tester,
    ) async {
      await open(tester);
      await listen(tester);
      expect(find.text('Music paused'), findsNothing);
    });

    testWidgets('the sound line follows the voice and rests when it is quiet', (
      tester,
    ) async {
      await open(tester);
      await listen(tester);
      double tallest() => [
        for (var i = 0; i < 18; i++)
          tester.getSize(find.byKey(Key('assistant-wave-$i'))).height,
      ].reduce((a, b) => a > b ? a : b);
      final flat = tallest();
      ui.input.level(0.9);
      await settleUi(tester);
      expect(tallest(), greaterThan(flat + 8));
      ui.input.level(0);
      await settleUi(tester);
      expect(tallest(), flat);
    });

    testWidgets('the sound line stays flat when motion is off', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await open(tester);
      await listen(tester);
      final before = tester.getSize(find.byKey(const Key('assistant-wave-7')));
      ui.input.level(0.9);
      await settleUi(tester);
      expect(tester.getSize(find.byKey(const Key('assistant-wave-7'))), before);
    });

    testWidgets('a refused microphone says so, asks once, opens settings', (
      tester,
    ) async {
      ui.micPort
        ..current = MicStatus.denied
        ..answer = MicStatus.denied;
      await open(tester);
      await tester.tap(find.byKey(_mic));
      await settleUi(tester);
      expect(
        find.text('Microphone is off. You can still type.'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.mic_off_rounded), findsOneWidget);
      await tester.tap(find.byKey(_mic));
      await settleUi(tester);
      expect(ui.micPort.requests, 1);
      await tester.tap(find.byKey(const Key('assistant-mic-settings')));
      await settleUi(tester);
      expect(ui.micPort.settingsOpened, 1);
    });

    testWidgets('another microphone notice is said as it came', (tester) async {
      await open(tester);
      await listen(tester);
      ui.input.heardNothing();
      await settleUi(tester);
      expect(
        find.text("I didn't catch that. Tap the mic to try again."),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('assistant-mic-settings')),
        findsNothing,
        reason: 'settings cannot help here',
      );
    });
  });

  group('layout', () {
    testWidgets('long titles at a large font fit a small phone', (
      tester,
    ) async {
      ui.backend.script = (_) => _reply(
        Edge.longTitle,
        before: [
          CardsEvent(
            kind: CardsKind.results,
            items: [
              AssistantCard(
                id: 1,
                title: Edge.longTitle,
                artist: Edge.longArtist,
                album: Edge.arabic,
              ),
              AssistantCard(
                id: 2,
                title: Edge.japanese,
                artist: Edge.emoji,
                album: Edge.hebrew,
              ),
            ],
            total: 2,
          ),
          ConfirmEvent(
            draftId: 'd1',
            name: Edge.longTitle,
            tracks: [card(1)],
            count: 1,
          ),
        ],
      );
      await showAssistant(
        tester,
        ui,
        ChatPage(onUseSearch: () {}),
        textScale: 2.0,
      );
      await _sendText(tester, Edge.longArtist);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the panels, the strip and the box fit 360 x 640 at 2x font', (
      tester,
    ) async {
      ui.player.startWith([card(1).toTrack(), card(2).toTrack()]);
      setPhone(tester, width: 360, height: 640, textScale: 2.0);
      await tester.pumpWidget(ui.app(ChatPage(onUseSearch: () {})));
      await settleUi(tester);
      ui.network.add(true);
      await settleUi(tester);
      expect(tester.takeException(), isNull);
      ui.network.add(false);
      await settleUi(tester);
      await tester.tap(find.byKey(_mic));
      await settleUi(tester);
      ui.input.partial('play something calm for a long drive tonight please');
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('search with a starting query', () {
    clientTestWidgets(
      'fills the field and runs the search when it opens',
      (tester) async {
        setPhone(tester);
        await tester.pumpWidget(
          ui.app(
            const Scaffold(body: SearchView(initialQuery: 'Kun Faya Kun')),
          ),
        );
        await settleScreen(tester);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'Kun Faya Kun',
        );
        expect(find.text('Search your library'), findsNothing);
        expect(find.text('Track 1'), findsOneWidget);
      },
      respond: routes({'/tracks/search': manyTracks(2)}),
    );

    clientTestWidgets('without one the page is as it was', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(ui.app(const Scaffold(body: SearchView())));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '',
      );
      expect(find.text('Search your library'), findsOneWidget);
    }, respond: routes(const {}));
  });
}
