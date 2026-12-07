import 'dart:collection';

import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/assistant/request.dart';

/// What happened when an action ran.
class ActionOutcome {
  const ActionOutcome({
    required this.actionId,
    required this.type,
    required this.ok,
    required this.label,
    this.failure,
    this.undoable = false,
    this.startedPlayback = false,
  });

  final String actionId;

  /// `play` or `control`, as the server names them.
  final String type;
  final bool ok;

  /// A short line for the chat: "Playing 3 tracks", "Paused".
  final String label;

  /// Why it failed, as a short stable code the server may read.
  final String? failure;

  /// Undo can bring the player back.
  final bool undoable;

  /// Music is playing because of this action. Voice mode leaves the music alone
  /// on exit only when this never happened.
  final bool startedPlayback;
}

/// Carries out the actions the assistant asks for on the real player.
///
/// Every action id is run once, however many times the server sends it. The
/// latest action can be undone. An action that fails is kept to be reported in
/// the next request, so the assistant does not claim it worked.
class ActionExecutor {
  ActionExecutor(
    this._player, {
    this.rememberActions = 500,
    this.maxFailures = 5,
  });

  final PlaybackPort _player;

  /// How many action ids are remembered for deduplication.
  final int rememberActions;

  /// How many failures the server takes in one request.
  final int maxFailures;

  final LinkedHashSet<String> _seen = LinkedHashSet<String>();
  final List<FailedAction> _failures = [];
  String? _undoId;
  PlayerSnapshot? _undoSnapshot;

  /// Volume change of one "volume up" or "volume down".
  static const volumeStep = 0.1;

  /// The action that Undo would undo, or null.
  String? get undoableId => _undoId;

  /// Runs [action], or returns null when its id has been run before.
  Future<ActionOutcome?> run(AssistantAction action) async {
    if (!_remember(action.actionId)) return null;
    final before = _player.snapshot();
    ActionOutcome outcome;
    try {
      outcome = await _execute(action, before);
    } on Object {
      outcome = _failed(action, 'player_error');
    }
    if (outcome.ok && outcome.undoable) {
      _undoId = action.actionId;
      _undoSnapshot = before;
    } else if (!outcome.ok) {
      _undoId = null;
      _undoSnapshot = null;
      _failures.add(
        FailedAction(
          actionId: outcome.actionId,
          type: outcome.type,
          reason: outcome.failure,
        ),
      );
      while (_failures.length > maxFailures) {
        _failures.removeAt(0);
      }
    } else {
      // A new action that cannot be undone ends the chance to undo the last.
      _undoId = null;
      _undoSnapshot = null;
    }
    return outcome;
  }

  /// Puts the player back as it was before action [actionId], when that is
  /// still the latest action. Returns whether it did.
  Future<bool> undo(String actionId) async {
    final snapshot = _undoSnapshot;
    if (_undoId != actionId || snapshot == null) return false;
    _undoId = null;
    _undoSnapshot = null;
    try {
      await _player.restore(snapshot);
      return true;
    } on Object {
      return false;
    }
  }

  /// Ends the chance to undo the latest action, for an action that was done
  /// some other way and has its own Undo.
  void forgetUndo() {
    _undoId = null;
    _undoSnapshot = null;
  }

  /// The failures to report, once. The next call returns none until another
  /// action fails.
  List<FailedAction> takeFailures() {
    final out = List<FailedAction>.of(_failures);
    _failures.clear();
    return out;
  }

  /// Gives back failures that [takeFailures] returned but the server never
  /// heard, such as when the request did not go out.
  void putBack(List<FailedAction> failures) {
    _failures.insertAll(0, failures);
    while (_failures.length > maxFailures) {
      _failures.removeAt(0);
    }
  }

  /// Drops the failure recorded for [actionId], for an action the server never
  /// asked for.
  void forgetFailure(String actionId) =>
      _failures.removeWhere((f) => f.actionId == actionId);

  bool _remember(String id) {
    if (_seen.contains(id)) return false;
    _seen.add(id);
    while (_seen.length > rememberActions) {
      _seen.remove(_seen.first);
    }
    return true;
  }

  Future<ActionOutcome> _execute(
    AssistantAction action,
    PlayerSnapshot before,
  ) => switch (action) {
    PlayAction() => _play(action, before),
    ControlAction() => _control(action, before),
    UnknownAction() => Future.value(_failed(action, 'unsupported')),
  };

  ActionOutcome _failed(AssistantAction action, String reason) => ActionOutcome(
    actionId: action.actionId,
    type: switch (action) {
      PlayAction() => 'play',
      ControlAction() => 'control',
      UnknownAction(:final type) => type,
    },
    ok: false,
    label: "Couldn't do that",
    failure: reason,
  );

  Future<ActionOutcome> _play(PlayAction action, PlayerSnapshot before) async {
    final tracks = [for (final c in action.tracks) c.toTrack()];
    if (tracks.isEmpty) return _failed(action, 'no_tracks');
    final name = tracks.length == 1
        ? tracks.single.title
        : '${tracks.length} tracks';
    final String label;
    // With nothing queued there is nothing to go after, so every mode starts
    // the tracks.
    if (action.mode == PlayMode.replace || !before.hasQueue) {
      await _player.playNow(tracks, shuffle: action.shuffle);
      label = 'Playing $name';
    } else if (action.mode == PlayMode.next) {
      await _player.playNext(tracks);
      label = tracks.length == 1 ? '$name plays next' : '$name play next';
    } else {
      await _player.append(tracks);
      label = 'Added $name to the queue';
    }
    return ActionOutcome(
      actionId: action.actionId,
      type: 'play',
      ok: true,
      label: label,
      undoable: true,
      startedPlayback: true,
    );
  }

  Future<ActionOutcome> _control(
    ControlAction action,
    PlayerSnapshot before,
  ) async {
    ActionOutcome done(String label, {bool started = false}) => ActionOutcome(
      actionId: action.actionId,
      type: 'control',
      ok: true,
      label: label,
      undoable: true,
      startedPlayback: started,
    );

    final needsQueue = const {
      ControlKind.pause,
      ControlKind.resume,
      ControlKind.next,
      ControlKind.previous,
      ControlKind.stop,
      ControlKind.seek,
    }.contains(action.kind);
    if (needsQueue && !before.hasQueue) {
      return _failed(action, 'nothing_playing');
    }

    final value = action.value;
    switch (action.kind) {
      case ControlKind.pause:
        await _player.pause();
        return done('Paused');
      case ControlKind.resume:
        await _player.resume();
        return done('Resumed', started: true);
      case ControlKind.next:
        await _player.next();
        return done('Skipped to the next track');
      case ControlKind.previous:
        await _player.previous();
        return done('Went back a track');
      case ControlKind.stop:
        await _player.stop();
        return done('Stopped');
      case ControlKind.clearQueue:
        if (!before.hasQueue) return done('The queue is already empty');
        await _player.clearQueue();
        return done('Cleared the queue');
      case ControlKind.seek:
        if (value == null || value < 0) return _failed(action, 'bad_value');
        await _player.seek(Duration(milliseconds: (value * 1000).round()));
        return done('Jumped to ${_clock(value)}');
      case ControlKind.volumeUp:
        await _player.setVolume((before.volume + volumeStep).clamp(0.0, 1.0));
        return done('Volume up');
      case ControlKind.volumeDown:
        await _player.setVolume((before.volume - volumeStep).clamp(0.0, 1.0));
        return done('Volume down');
      case ControlKind.setVolume:
        if (value == null || value < 0) return _failed(action, 'bad_value');
        await _player.setVolume((value / 100).clamp(0.0, 1.0));
        return done('Volume ${value.round().clamp(0, 100)}%');
      case ControlKind.shuffleOn:
        await _player.setShuffle(true);
        return done('Shuffle on');
      case ControlKind.shuffleOff:
        await _player.setShuffle(false);
        return done('Shuffle off');
      case ControlKind.repeatOff:
        await _player.setRepeat(RepeatSetting.off);
        return done('Repeat off');
      case ControlKind.repeatAll:
        await _player.setRepeat(RepeatSetting.all);
        return done('Repeat all');
      case ControlKind.repeatOne:
        await _player.setRepeat(RepeatSetting.one);
        return done('Repeat one');
    }
  }

  static String _clock(double seconds) {
    final total = seconds.round();
    final m = total ~/ 60;
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}
