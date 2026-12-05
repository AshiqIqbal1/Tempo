import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/sse.dart';

List<(String, String)> _pairs(Iterable<SseFrame> frames) => [
  for (final f in frames) (f.event, f.data),
];

/// Feeds [text] to a fresh parser in pieces of [size] characters.
List<SseFrame> _parseInPieces(String text, int size) {
  final parser = SseParser();
  final out = <SseFrame>[];
  for (var i = 0; i < text.length; i += size) {
    out.addAll(parser.add(text.substring(i, (i + size).clamp(0, text.length))));
  }
  return out;
}

void main() {
  group('SseParser', () {
    test('reads one event', () {
      final frames = SseParser().add('event: delta\ndata: {"text":"Hi"}\n\n');
      expect(_pairs(frames), [('delta', '{"text":"Hi"}')]);
    });

    test('reads several events from one chunk, in order', () {
      final frames = SseParser().add(
        'event: status\ndata: a\n\nevent: delta\ndata: b\n\nevent: done\ndata: c\n\n',
      );
      expect(_pairs(frames), [('status', 'a'), ('delta', 'b'), ('done', 'c')]);
    });

    test('holds an event until its blank line arrives', () {
      final parser = SseParser();
      expect(parser.add('event: delta\ndata: {"te'), isEmpty);
      expect(parser.add('xt":"x"}\n'), isEmpty);
      expect(_pairs(parser.add('\n')), [('delta', '{"text":"x"}')]);
    });

    test('gives the same events however the stream is cut', () {
      const stream =
          'event: status\ndata: {"step":"thinking"}\n\n'
          'event: delta\ndata: {"text":"Hello"}\n\n'
          ': keep-alive\n\n'
          'event: done\ndata: {"conversation_id":4}\n\n';
      final whole = _pairs(SseParser().add(stream));
      expect(whole, hasLength(3));
      for (var size = 1; size <= stream.length; size++) {
        expect(
          _pairs(_parseInPieces(stream, size)),
          whole,
          reason: 'size $size',
        );
      }
    });

    test('accepts CRLF and bare CR line ends', () {
      expect(_pairs(SseParser().add('event: delta\r\ndata: a\r\n\r\n')), [
        ('delta', 'a'),
      ]);
      expect(_pairs(SseParser().add('event: delta\rdata: a\r\r')), [
        ('delta', 'a'),
      ]);
    });

    test('a CRLF split between two chunks is one line end, not two', () {
      final parser = SseParser();
      final frames = [
        ...parser.add('event: delta\r'),
        ...parser.add('\ndata: a\r'),
        ...parser.add('\n\r'),
        ...parser.add('\nevent: done\ndata: b\n\n'),
      ];
      expect(_pairs(frames), [('delta', 'a'), ('done', 'b')]);
    });

    test('joins several data lines with a line feed', () {
      final frames = SseParser().add('event: delta\ndata: one\ndata: two\n\n');
      expect(_pairs(frames), [('delta', 'one\ntwo')]);
    });

    test('ignores comments, id and retry fields', () {
      final frames = SseParser().add(
        ': hello\nid: 7\nretry: 3000\nevent: delta\ndata: a\n\n',
      );
      expect(_pairs(frames), [('delta', 'a')]);
    });

    test('removes one leading space after the colon and no more', () {
      expect(_pairs(SseParser().add('event:delta\ndata:  two\n\n')), [
        ('delta', ' two'),
      ]);
    });

    test('an event with no name is called message', () {
      expect(_pairs(SseParser().add('data: x\n\n')), [('message', 'x')]);
    });

    test('blank lines on their own make no event', () {
      expect(SseParser().add('\n\n\n'), isEmpty);
      expect(SseParser().add('event: delta\n\n'), isEmpty);
    });

    test('the event name does not leak into the next event', () {
      final frames = SseParser().add('event: delta\ndata: a\n\ndata: b\n\n');
      expect(_pairs(frames), [('delta', 'a'), ('message', 'b')]);
    });
  });

  group('sseFrames', () {
    test('decodes UTF-8 that is cut in the middle of a character', () async {
      final bytes = utf8.encode(
        'event: delta\ndata: {"text":"Beyoncé \u{266A}"}\n\n',
      );
      for (var size = 1; size < bytes.length; size++) {
        final chunks = <List<int>>[
          for (var i = 0; i < bytes.length; i += size)
            bytes.sublist(i, (i + size).clamp(0, bytes.length)),
        ];
        final frames = await sseFrames(Stream.fromIterable(chunks)).toList();
        expect(_pairs(frames), [
          ('delta', '{"text":"Beyoncé \u{266A}"}'),
        ], reason: 'chunk size $size');
      }
    });

    test('an event cut off by the end of the stream is dropped', () async {
      final frames = await sseFrames(
        Stream.value(
          utf8.encode('event: delta\ndata: a\n\nevent: delta\ndata: b'),
        ),
      ).toList();
      expect(_pairs(frames), [('delta', 'a')]);
    });

    test(
      'hands over each event as it completes, before the stream ends',
      () async {
        final controller = StreamController<List<int>>();
        final seen = <String>[];
        final done = sseFrames(
          controller.stream,
        ).listen((f) => seen.add(f.data)).asFuture<void>();
        controller.add(utf8.encode('event: delta\ndata: first\n\n'));
        await Future<void>.delayed(Duration.zero);
        expect(seen, ['first']);
        controller.add(utf8.encode('event: delta\ndata: second\n\n'));
        await controller.close();
        await done;
        expect(seen, ['first', 'second']);
      },
    );

    test('bad UTF-8 does not end the stream', () async {
      final frames = await sseFrames(
        Stream.value([
          ...utf8.encode('event: delta\ndata: a'),
          0xff,
          ...utf8.encode('\n\n'),
        ]),
      ).toList();
      expect(frames, hasLength(1));
      expect(frames.single.data, startsWith('a'));
    });
  });
}
