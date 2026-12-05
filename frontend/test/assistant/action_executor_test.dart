import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/action_executor.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/playback.dart';

import '../support/fakes.dart' show trackModel;
import 'fake_playback.dart';
import 'support.dart' show card;

PlayAction _play(
  String id,
  List<int> ids, {
  PlayMode mode = PlayMode.replace,
  bool shuffle = false,
}) => PlayAction(
  id,
  tracks: [for (final i in ids) card(i)],
  mode: mode,
  shuffle: shuffle,
);

ControlAction _control(String id, ControlKind kind, [double? value]) =>
    ControlAction(id, kind, value: value);

void main() {
  late FakePlayback player;
  late ActionExecutor exec;

  setUp(() {
    player = FakePlayback();
    exec = ActionExecutor(player);
  });

  group('play', () {
    test('replace starts the tracks now', () async {
      final out = (await exec.run(_play('a1', [1, 2, 3])))!;
      expect(out.ok, isTrue);
      expect(player.calls, ['playNow']);
      expect(player.queue.map((t) => t.id), [1, 2, 3]);
      expect(player.playing, isTrue);
      expect(out.startedPlayback, isTrue);
      expect(out.label, 'Playing 3 tracks');
    });

    test('names a single track', () async {
      final out = (await exec.run(_play('a1', [4])))!;
      expect(out.label, 'Playing Song 4');
    });

    test('shuffle turns shuffle on for the new queue', () async {
      await exec.run(_play('a1', [1, 2, 3], shuffle: true));
      expect(player.shuffle, isTrue);
    });

    test('next goes after the current track', () async {
      player.startWith([trackModel(1), trackModel(2)]);
      final out = (await exec.run(_play('a1', [8, 9], mode: PlayMode.next)))!;
      expect(player.queue.map((t) => t.id), [1, 8, 9, 2]);
      expect(out.label, '2 tracks play next');
      expect(out.startedPlayback, isTrue);
    });

    test('append goes to the end of the queue', () async {
      player.startWith([trackModel(1), trackModel(2)]);
      final out = (await exec.run(_play('a1', [8], mode: PlayMode.append)))!;
      expect(player.queue.map((t) => t.id), [1, 2, 8]);
      expect(out.label, 'Added Song 8 to the queue');
    });

    test('next and append with nothing queued just play them', () async {
      await exec.run(_play('a1', [5], mode: PlayMode.next));
      expect(player.calls, ['playNow']);
      player.calls.clear();
      player.queue = [];
      await exec.run(_play('a2', [6], mode: PlayMode.append));
      expect(player.calls, ['playNow']);
    });

    test('no tracks is a failure, not a silent success', () async {
      final out = (await exec.run(_play('a1', [])))!;
      expect(out.ok, isFalse);
      expect(out.failure, 'no_tracks');
      expect(player.calls, isEmpty);
    });
  });

  group('control', () {
    setUp(
      () => player.startWith([trackModel(1), trackModel(2), trackModel(3)]),
    );

    test('pause and resume', () async {
      expect(
        (await exec.run(_control('c1', ControlKind.pause)))!.label,
        'Paused',
      );
      expect(player.playing, isFalse);
      final resumed = (await exec.run(_control('c2', ControlKind.resume)))!;
      expect(resumed.label, 'Resumed');
      expect(player.playing, isTrue);
      expect(resumed.startedPlayback, isTrue);
    });

    test('pause does not count as starting music', () async {
      final out = (await exec.run(_control('c1', ControlKind.pause)))!;
      expect(out.startedPlayback, isFalse);
    });

    test('next and previous', () async {
      await exec.run(_control('c1', ControlKind.next));
      expect(player.index, 1);
      await exec.run(_control('c2', ControlKind.previous));
      expect(player.index, 0);
    });

    test('stop', () async {
      await exec.run(_control('c1', ControlKind.stop));
      expect(player.playing, isFalse);
    });

    test('seek takes seconds', () async {
      await exec.run(_control('c1', ControlKind.seek, 75));
      expect(player.position, const Duration(seconds: 75));
    });

    test('seek and set_volume need their value', () async {
      final seek = (await exec.run(_control('c1', ControlKind.seek)))!;
      expect(seek.failure, 'bad_value');
      final vol = (await exec.run(_control('c2', ControlKind.setVolume)))!;
      expect(vol.failure, 'bad_value');
      expect(player.calls, isEmpty);
    });

    test('volume moves in steps and set_volume is a percentage', () async {
      player.volume = 0.5;
      await exec.run(_control('c1', ControlKind.volumeUp));
      expect(player.volume, closeTo(0.6, 1e-9));
      await exec.run(_control('c2', ControlKind.volumeDown));
      await exec.run(_control('c3', ControlKind.volumeDown));
      expect(player.volume, closeTo(0.4, 1e-9));
      await exec.run(_control('c4', ControlKind.setVolume, 25));
      expect(player.volume, closeTo(0.25, 1e-9));
      await exec.run(_control('c5', ControlKind.setVolume, 250));
      expect(player.volume, 1.0);
      player.volume = 0.95;
      await exec.run(_control('c6', ControlKind.volumeUp));
      expect(player.volume, 1.0);
    });

    test('shuffle and repeat', () async {
      await exec.run(_control('c1', ControlKind.shuffleOn));
      expect(player.shuffle, isTrue);
      await exec.run(_control('c2', ControlKind.shuffleOff));
      expect(player.shuffle, isFalse);
      await exec.run(_control('c3', ControlKind.repeatAll));
      expect(player.repeat, RepeatSetting.all);
      await exec.run(_control('c4', ControlKind.repeatOne));
      expect(player.repeat, RepeatSetting.one);
      await exec.run(_control('c5', ControlKind.repeatOff));
      expect(player.repeat, RepeatSetting.off);
    });

    test('shuffle and repeat work with nothing queued', () async {
      player.queue = [];
      final out = (await exec.run(_control('c1', ControlKind.shuffleOn)))!;
      expect(out.ok, isTrue);
      expect(player.shuffle, isTrue);
    });

    test('moving through a queue that is not there fails plainly', () async {
      player.queue = [];
      for (final kind in [
        ControlKind.pause,
        ControlKind.resume,
        ControlKind.next,
        ControlKind.previous,
        ControlKind.stop,
      ]) {
        final out = (await exec.run(_control('c-${kind.name}', kind)))!;
        expect(out.failure, 'nothing_playing', reason: kind.name);
      }
      expect(player.calls, isEmpty);
    });

    test('an action this version does not know fails as unsupported', () async {
      final out = (await exec.run(const UnknownAction('u1', 'teleport')))!;
      expect(out.ok, isFalse);
      expect(out.failure, 'unsupported');
    });
  });

  group('the same action twice', () {
    test('is done once', () async {
      final first = await exec.run(_play('dup', [1, 2]));
      final second = await exec.run(_play('dup', [7, 8, 9]));
      expect(first, isNotNull);
      expect(second, isNull, reason: 'a repeat is not run and not reported');
      expect(player.calls, ['playNow']);
      expect(player.queue.map((t) => t.id), [1, 2]);
    });

    test('is not retried after it failed', () async {
      player.failWith = StateError('boom');
      final first = (await exec.run(_play('dup', [1])))!;
      expect(first.ok, isFalse);
      expect(await exec.run(_play('dup', [1])), isNull);
      expect(player.calls, ['playNow']);
    });

    test('control actions are deduplicated too', () async {
      player.startWith([trackModel(1), trackModel(2)]);
      await exec.run(_control('c1', ControlKind.next));
      await exec.run(_control('c1', ControlKind.next));
      expect(player.calls, ['next']);
    });

    test('is remembered for many later actions', () async {
      player.startWith([trackModel(1), trackModel(2)]);
      await exec.run(_control('first', ControlKind.pause));
      for (var i = 0; i < 150; i++) {
        await exec.run(_control('later-$i', ControlKind.pause));
      }
      player.calls.clear();
      expect(await exec.run(_control('first', ControlKind.pause)), isNull);
      expect(player.calls, isEmpty);
    });

    test('the memory is bounded', () async {
      player.startWith([trackModel(1)]);
      final small = ActionExecutor(player, rememberActions: 5);
      for (var i = 0; i < 6; i++) {
        await small.run(_control('id-$i', ControlKind.pause));
      }
      player.calls.clear();
      // The oldest id has been forgotten, the newest has not.
      expect(await small.run(_control('id-5', ControlKind.pause)), isNull);
      expect(await small.run(_control('id-0', ControlKind.pause)), isNotNull);
    });
  });

  group('undo', () {
    test('brings back the queue, track, position and play state', () async {
      player.startWith(
        [trackModel(1), trackModel(2), trackModel(3)],
        at: 1,
        pos: const Duration(seconds: 42),
      );
      final out = (await exec.run(_play('a1', [7, 8])))!;
      expect(out.undoable, isTrue);
      expect(player.queue.map((t) => t.id), [7, 8]);

      expect(await exec.undo('a1'), isTrue);
      expect(player.queue.map((t) => t.id), [1, 2, 3]);
      expect(player.index, 1);
      expect(player.position, const Duration(seconds: 42));
      expect(player.playing, isTrue);
    });

    test('brings back a paused player paused', () async {
      player.startWith([trackModel(1), trackModel(2)], isPlaying: false);
      await exec.run(_play('a1', [7]));
      expect(player.playing, isTrue);
      await exec.undo('a1');
      expect(player.playing, isFalse);
    });

    test('undoing a pause plays again', () async {
      player.startWith([trackModel(1), trackModel(2)]);
      await exec.run(_control('c1', ControlKind.pause));
      expect(player.playing, isFalse);
      expect(await exec.undo('c1'), isTrue);
      expect(player.playing, isTrue);
    });

    test('undoing a skip goes back to the track and position', () async {
      player.startWith([
        trackModel(1),
        trackModel(2),
      ], pos: const Duration(seconds: 30));
      await exec.run(_control('c1', ControlKind.next));
      expect(player.index, 1);
      await exec.undo('c1');
      expect(player.index, 0);
      expect(player.position, const Duration(seconds: 30));
    });

    test('works once', () async {
      player.startWith([trackModel(1)]);
      await exec.run(_control('c1', ControlKind.pause));
      expect(await exec.undo('c1'), isTrue);
      expect(await exec.undo('c1'), isFalse);
    });

    test('only the latest action can be undone', () async {
      player.startWith([trackModel(1), trackModel(2)]);
      await exec.run(_control('c1', ControlKind.pause));
      await exec.run(_control('c2', ControlKind.resume));
      expect(exec.undoableId, 'c2');
      expect(await exec.undo('c1'), isFalse);
      expect(player.playing, isTrue, reason: 'nothing changed');
      expect(await exec.undo('c2'), isTrue);
    });

    test('an action that failed has nothing to undo', () async {
      player.startWith([trackModel(1)]);
      player.failWith = StateError('boom');
      final out = (await exec.run(_control('c1', ControlKind.pause)))!;
      expect(out.undoable, isFalse);
      expect(exec.undoableId, isNull);
      expect(await exec.undo('c1'), isFalse);
    });

    test(
      'when nothing was queued before, undo stops and empties the player',
      () async {
        await exec.run(_play('a1', [7]));
        expect(await exec.undo('a1'), isTrue);
        expect(player.queue, isEmpty);
        expect(player.playing, isFalse);
      },
    );

    test('a player that fails to restore reports false', () async {
      player.startWith([trackModel(1)]);
      await exec.run(_control('c1', ControlKind.pause));
      player.failWith = StateError('boom');
      expect(await exec.undo('c1'), isFalse);
    });
  });

  group('failures are reported in the next request', () {
    test('a failed action is handed over once', () async {
      player.failWith = StateError('no audio');
      await exec.run(_play('a1', [1]));
      final failures = exec.takeFailures();
      expect(failures, hasLength(1));
      expect(failures.single.actionId, 'a1');
      expect(failures.single.type, 'play');
      expect(failures.single.reason, 'player_error');
      expect(exec.takeFailures(), isEmpty);
    });

    test('a control that failed says so', () async {
      player.queue = [];
      await exec.run(_control('c1', ControlKind.next));
      final f = exec.takeFailures().single;
      expect(f.type, 'control');
      expect(f.reason, 'nothing_playing');
    });

    test('actions that worked are not reported', () async {
      await exec.run(_play('a1', [1]));
      expect(exec.takeFailures(), isEmpty);
    });

    test('the server takes five, so the latest five are kept', () async {
      for (var i = 0; i < 8; i++) {
        await exec.run(UnknownAction('u$i', 'teleport'));
      }
      final failures = exec.takeFailures();
      expect(failures.map((f) => f.actionId), ['u3', 'u4', 'u5', 'u6', 'u7']);
    });

    test('failures put back are handed over again', () async {
      await exec.run(const UnknownAction('u1', 'teleport'));
      final taken = exec.takeFailures();
      exec.putBack(taken);
      expect(exec.takeFailures().single.actionId, 'u1');
    });
  });
}
