import 'dart:convert';

/// One server-sent event: its name and its data.
class SseFrame {
  const SseFrame(this.event, this.data);

  /// The `event:` field, or `message` when the server sent none.
  final String event;

  /// The `data:` lines, joined with a line feed.
  final String data;

  @override
  String toString() => 'SseFrame($event, $data)';
}

/// Reads a server-sent event stream a piece of text at a time.
///
/// It follows the event stream rules of the HTML standard: lines end with a
/// line feed, a carriage return or both (even when the two arrive in different
/// pieces), a blank line ends an event, lines that start with a colon are
/// comments, and one leading space after a field's colon is dropped. An event
/// without `data:` lines is not an event.
class SseParser {
  final StringBuffer _line = StringBuffer();
  final List<String> _data = [];
  String? _event;
  bool _skipLineFeed = false;

  /// Feeds the next [text] and returns the events it completed.
  List<SseFrame> add(String text) {
    final out = <SseFrame>[];
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (_skipLineFeed) {
        _skipLineFeed = false;
        if (unit == 0x0A) continue;
      }
      if (unit == 0x0A || unit == 0x0D) {
        _skipLineFeed = unit == 0x0D;
        _endLine(out);
      } else {
        _line.writeCharCode(unit);
      }
    }
    return out;
  }

  void _endLine(List<SseFrame> out) {
    final line = _line.toString();
    _line.clear();
    if (line.isEmpty) {
      if (_data.isNotEmpty) {
        final name = _event;
        out.add(
          SseFrame(
            name == null || name.isEmpty ? 'message' : name,
            _data.join('\n'),
          ),
        );
      }
      _data.clear();
      _event = null;
      return;
    }
    if (line.startsWith(':')) return;
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        _event = value;
      case 'data':
        _data.add(value);
    }
  }
}

/// The events of a response body, each as soon as it is complete. A last event
/// that the stream ended in the middle of is dropped. Bad UTF-8 becomes
/// replacement characters and does not end the stream.
Stream<SseFrame> sseFrames(Stream<List<int>> bytes) async* {
  final parser = SseParser();
  final text = bytes.transform(const Utf8Decoder(allowMalformed: true));
  await for (final piece in text) {
    for (final frame in parser.add(piece)) {
      yield frame;
    }
  }
}
