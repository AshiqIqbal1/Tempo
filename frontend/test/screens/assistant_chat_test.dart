import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/voice_command.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';

import '../assistant/support.dart';
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart' show Edge, TestCovers, loadBundledFonts;

const _input = Key('assistant-input');
const _send = Key('assistant-send');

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

void main() {
  late AssistantUi ui;
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });
  setUp(() => ui = AssistantUi());
  tearDown(() => ui.dispose());

  Future<void> open(WidgetTester tester, {VoidCallback? onUseSearch}) =>
      showAssistant(tester, ui, ChatPage(onUseSearch: onUseSearch ?? () {}));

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
      expect(tester.widget<TextField>(find.byKey(_input)).controller!.text, '');
    });

    testWidgets('send is off while the box is blank', (tester) async {
      await open(tester);
      expect(tester.widget<IconButton>(find.byKey(_send)).onPressed, isNull);
      await _type(tester, '   ');
      expect(tester.widget<IconButton>(find.byKey(_send)).onPressed, isNull);
      await _type(tester, 'hi');
      expect(tester.widget<IconButton>(find.byKey(_send)).onPressed, isNotNull);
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

    testWidgets('Stop ends a reply that is still coming', (tester) async {
      await open(tester);
      await _sendText(tester, 'tell me a story');
      expect(find.byKey(const Key('assistant-stop')), findsOneWidget);
      await tester.tap(find.byKey(const Key('assistant-stop')));
      await settleUi(tester);
      expect(ui.backend.last.canceled, isTrue);
      expect(find.byKey(const Key('assistant-stop')), findsNothing);
    });

    testWidgets('an example on the empty page sends itself', (tester) async {
      ui.backend.script = (_) => _reply('Sure.');
      await open(tester);
      await tester.tap(find.byKey(const Key('assistant-example-0')));
      await settleUi(tester);
      expect(ui.backend.requests, hasLength(1));
      expect(find.byKey(const Key('assistant-example-0')), findsNothing);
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
      expect(find.text('Now playing'), findsOneWidget);
      expect(find.text('Found'), findsOneWidget);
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
      expect(find.text('8 songs'), findsOneWidget);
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

    testWidgets('offline: a banner, free text refused, local commands work', (
      tester,
    ) async {
      ui.player.startWith([card(1).toTrack(), card(2).toTrack()]);
      await open(tester);
      ui.network.add(true);
      await settleUi(tester);
      expect(find.byKey(const Key('assistant-offline-banner')), findsOneWidget);
      expect(find.textContaining('offline'), findsWidgets);
      await _sendText(tester, 'play some jazz');
      expect(ui.backend.requests, isEmpty, reason: 'nothing leaves the phone');
      await _sendText(tester, 'pause');
      expect(ui.player.calls, contains('pause'));
      expect(find.text('Paused'), findsWidgets);
    });

    testWidgets('the banner goes when the phone is back online', (
      tester,
    ) async {
      await open(tester);
      ui.network.add(true);
      await settleUi(tester);
      ui.network.add(false);
      await settleUi(tester);
      expect(find.byKey(const Key('assistant-offline-banner')), findsNothing);
    });

    testWidgets('a used up day says when it comes back, and offers Search', (
      tester,
    ) async {
      ui.backend.chatError = HttpStatusException(
        429,
        'The free model is used up for today.',
        null,
        'quota_exhausted',
        const Duration(hours: 5),
      );
      var searches = 0;
      await open(tester, onUseSearch: () => searches++);
      await _sendText(tester, 'play jazz');
      final banner = find.byKey(const Key('assistant-limit-banner'));
      expect(banner, findsOneWidget);
      final back = ui.now.add(const Duration(hours: 5)).toLocal();
      final shown = MaterialLocalizations.of(
        tester.element(banner),
      ).formatTimeOfDay(TimeOfDay.fromDateTime(back));
      expect(
        find.descendant(of: banner, matching: find.textContaining(shown)),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('assistant-use-search')));
      expect(searches, 1);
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
      expect(find.byKey(const Key('assistant-offline-banner')), findsNothing);
      expect(find.byKey(const Key('assistant-limit-banner')), findsNothing);
      expect(
        tester.widget<TextField>(find.byKey(_input)).enabled,
        isNot(false),
      );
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

    testWidgets('the limit banner goes by itself when the time comes', (
      tester,
    ) async {
      ui.backend.chatError = HttpStatusException(
        429,
        'Used up for today.',
        null,
        'quota_exhausted',
        const Duration(hours: 2),
      );
      await open(tester);
      await _sendText(tester, 'play jazz');
      expect(find.byKey(const Key('assistant-limit-banner')), findsOneWidget);
      ui.backend.chatError = null;
      ui.backend.script = (_) => _reply('Back again.');
      ui.now = ui.now.add(const Duration(hours: 3));
      await tester.pump(const Duration(hours: 3));
      expect(find.byKey(const Key('assistant-limit-banner')), findsNothing);
      await _sendText(tester, 'play jazz again');
      expect(find.text('Back again.'), findsOneWidget);
    });

    testWidgets('with the limit used up, local commands still work', (
      tester,
    ) async {
      ui.player.startWith([card(1).toTrack(), card(2).toTrack()]);
      ui.backend.chatError = HttpStatusException(
        429,
        'Used up.',
        null,
        'quota_exhausted',
        const Duration(hours: 5),
      );
      await open(tester);
      await _sendText(tester, 'play jazz');
      ui.backend.chatError = null;
      await _sendText(tester, 'next');
      expect(ui.player.calls, contains('next'));
    });

    testWidgets('a long chat suggests starting a new one', (tester) async {
      ui.backend.script = (_) => _reply('Ok.', turns: 12);
      await open(tester);
      await _sendText(tester, 'hello');
      expect(find.byKey(const Key('assistant-new-chat-hint')), findsOneWidget);
      await tester.tap(find.byKey(const Key('assistant-new-chat-hint')));
      await settleUi(tester);
      expect(find.text('Ok.'), findsNothing);
      expect(find.byKey(const Key('assistant-new-chat-hint')), findsNothing);
    });

    testWidgets('New chat in the header clears the thread', (tester) async {
      ui.backend.script = (_) => _reply('Ok.');
      await open(tester);
      expect(find.byKey(const Key('assistant-new-chat')), findsNothing);
      await _sendText(tester, 'hello');
      await tester.tap(find.byKey(const Key('assistant-new-chat')));
      await settleUi(tester);
      expect(find.text('hello'), findsNothing);
    });
  });

  group('the microphone button', () {
    testWidgets(
      'fills the box live and leaves the words to fix before sending',
      (tester) async {
        ui.backend.script = (_) => _reply('Ok.');
        await open(tester);
        await tester.tap(find.byKey(const Key('assistant-mic')));
        await settleUi(tester);
        ui.input.partial('play jas');
        await tester.pump();
        String boxText() =>
            tester.widget<TextField>(find.byKey(_input)).controller!.text;
        expect(boxText(), 'play jas');
        ui.input.say('play jass', confidence: 0.2);
        await tester.pump();
        expect(boxText(), 'play jass');
        expect(ui.backend.requests, isEmpty, reason: 'never sent by itself');
        await tester.enterText(find.byKey(_input), 'play jazz');
        await tester.pump();
        await tester.tap(find.byKey(_send));
        await settleUi(tester);
        expect(ui.backend.requests.single.message, 'play jazz');
      },
    );

    testWidgets('a refused microphone says so, asks once, and opens settings', (
      tester,
    ) async {
      ui.micPort
        ..current = MicStatus.denied
        ..answer = MicStatus.denied;
      await open(tester);
      await tester.tap(find.byKey(const Key('assistant-mic')));
      await settleUi(tester);
      expect(find.text('Microphone is off'), findsOneWidget);
      await tester.tap(find.byKey(const Key('assistant-mic')));
      await settleUi(tester);
      expect(ui.micPort.requests, 1);
      await tester.tap(find.byKey(const Key('assistant-mic-settings')));
      await settleUi(tester);
      expect(ui.micPort.settingsOpened, 1);
    });

    testWidgets('while it listens the button says so', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const Key('assistant-mic')));
      await settleUi(tester);
      expect(find.byTooltip('Stop listening'), findsOneWidget);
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
  });
}
