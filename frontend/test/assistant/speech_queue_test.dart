import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/speech.dart';

import 'fake_voice.dart';

Future<void> _tick() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeSpeechClient client;
  late SpeechQueue queue;
  late int started;
  late int idle;

  setUp(() {
    client = FakeSpeechClient();
    started = 0;
    idle = 0;
    queue = SpeechQueue(
      client,
      onStarted: () => started++,
      onIdle: () => idle++,
    );
  });

  test('the first sentence is spoken at once', () async {
    queue.add('Playing it now.');
    await _tick();
    expect(client.spoken, ['Playing it now.']);
    expect(started, 1);
    expect(queue.busy, isTrue);
  });

  test('sentences follow one another and never overlap', () async {
    queue.add('One.');
    queue.add('Two.');
    queue.add('Three.');
    await _tick();
    expect(client.spoken, ['One.']);
    client.finish();
    await _tick();
    expect(client.spoken, ['One.', 'Two.']);
    client.finish();
    await _tick();
    client.finish();
    await _tick();
    expect(client.spoken, ['One.', 'Two.', 'Three.']);
    expect(client.maxOverlap, 1);
    expect(started, 1, reason: 'speech started once for the whole reply');
    expect(idle, 1);
    expect(queue.busy, isFalse);
  });

  test('a sentence added while speaking waits its turn', () async {
    queue.add('One.');
    await _tick();
    queue.add('Two.');
    await _tick();
    expect(client.spoken, ['One.']);
    client.finish();
    await _tick();
    expect(client.spoken, ['One.', 'Two.']);
  });

  test('stop silences the voice and drops what was waiting', () async {
    queue.add('One.');
    queue.add('Two.');
    queue.add('Three.');
    await _tick();
    await queue.stop();
    await _tick();
    expect(client.stops, 1);
    expect(client.spoken, ['One.'], reason: 'the rest are never spoken');
    expect(queue.busy, isFalse);
  });

  test('stopping does not announce the end of a reply', () async {
    queue.add('One.');
    await _tick();
    await queue.stop();
    await _tick();
    expect(idle, 0, reason: 'idle is for a reply that finished');
  });

  test('a sentence added after a stop is spoken', () async {
    queue.add('One.');
    await _tick();
    await queue.stop();
    queue.add('Fresh.');
    await _tick();
    expect(client.spoken, ['One.', 'Fresh.']);
    expect(started, 2);
  });

  test('a voice that fails skips the sentence and carries on', () async {
    final errors = <Object>[];
    queue = SpeechQueue(client, onError: errors.add, onIdle: () => idle++);
    client.failNext = true;
    queue.add('Lost.');
    queue.add('Heard.');
    await _tick();
    await _tick();
    expect(client.spoken, ['Lost.', 'Heard.']);
    expect(errors, hasLength(1));
    client.finish();
    await _tick();
    expect(idle, 1);
  });

  test('text with nothing to say is skipped', () async {
    queue.add('\u{1F3B5}');
    queue.add('***');
    queue.add('  ');
    await _tick();
    expect(client.spoken, isEmpty);
    expect(queue.busy, isFalse);
  });

  test('markdown marks are not spoken', () async {
    queue.add('**Playing** _it_.');
    await _tick();
    expect(client.spoken, ['Playing it.']);
  });

  test('drained completes when the last sentence has been spoken', () async {
    queue.add('One.');
    await _tick();
    var done = false;
    unawaited(queue.drained.then((_) => done = true));
    await _tick();
    expect(done, isFalse);
    client.finish();
    await _tick();
    expect(done, isTrue);
  });

  test('drained completes at once when nothing is queued', () async {
    await queue.drained;
  });

  test('drained completes when the speech is stopped', () async {
    queue.add('One.');
    await _tick();
    var done = false;
    unawaited(queue.drained.then((_) => done = true));
    await queue.stop();
    await _tick();
    expect(done, isTrue);
  });

  test('stop with nothing speaking does nothing harmful', () async {
    await queue.stop();
    expect(client.stops, 0);
  });
}
