import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/action_executor.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/assistant/song_question.dart';
import 'package:tempo/src/assistant/voice_command.dart';
import 'package:tempo/src/data/playlist_repository.dart';

/// What carrying out a command did.
class VoiceRun {
  const VoiceRun({
    required this.line,
    this.label,
    this.ok = true,
    this.startedPlayback = false,
    this.undo,
    this.question,
  }) : canceled = false;

  const VoiceRun.canceled()
    : line = '',
      label = null,
      ok = true,
      startedPlayback = false,
      undo = null,
      question = null,
      canceled = true;

  /// What is shown and said: what was chosen, or what was found.
  final String line;

  /// The short note under the reply, or null for an answer that did nothing.
  final String? label;
  final bool ok;
  final bool startedPlayback;

  /// Takes back a change to a playlist. Null when the player's own Undo
  /// applies, or when there is nothing to undo.
  final Future<bool> Function()? undo;

  /// The songs that were asked about instead of one being played. [line] is
  /// the question, and nothing has started.
  final SongQuestion? question;

  /// The person cut it off before it did anything.
  final bool canceled;
}

/// Does what the server's command reader found, on the player and the person's
/// playlists, and says what it did.
///
/// A guess is said as one ("I think you meant ..."), and is done all the same.
/// When two or three songs are as near as each other, nothing is guessed: the
/// songs are asked about and nothing starts. Playing is announced before it
/// starts, so the voice is not talking over the song.
class VoiceCommandRunner {
  VoiceCommandRunner({
    required this._player,
    required this._executor,
    required PlaylistRepository Function() playlists,
    required this._playlistsChanged,
  }) : _playlistsOf = playlists;

  final PlaybackPort _player;
  final ActionExecutor _executor;
  // Looked up when a command needs it: most commands never touch a playlist.
  final PlaylistRepository Function() _playlistsOf;
  final void Function() _playlistsChanged;

  PlaylistRepository get _playlists => _playlistsOf();

  /// The playlist that "like this" adds to.
  static const likedSongs = 'Liked Songs';

  /// Runs [resolution] as action [actionId].
  ///
  /// [announce] is awaited with the line before music starts, so that a voice
  /// can say it first. It answers whether to go on. [canceled] is asked after
  /// that as well: when it is true nothing is done.
  Future<VoiceRun> run(
    VoiceResolution resolution,
    String actionId, {
    Future<bool> Function(String line)? announce,
    bool Function()? canceled,
  }) {
    final r = resolution;
    return switch (r.action) {
      VoiceAction.playSong ||
      VoiceAction.playAlbum ||
      VoiceAction.playArtist ||
      VoiceAction.playPlaylist ||
      VoiceAction.playNext ||
      VoiceAction.addToQueue => _play(r, actionId, announce, canceled),
      VoiceAction.chooseSong => Future.value(_ask(r)),
      VoiceAction.clearQueue => _clear(actionId),
      VoiceAction.like => _add(
        r,
        playlistId: r.playlistId,
        name: r.name.isEmpty ? likedSongs : r.name,
        liked: true,
      ),
      VoiceAction.addToPlaylist => _add(
        r,
        playlistId: r.playlistId,
        name: r.name,
        liked: false,
      ),
      VoiceAction.whatIsPlaying => Future.value(_whatIsPlaying()),
    };
  }

  // ---- playing ----

  Future<VoiceRun> _play(
    VoiceResolution r,
    String id,
    Future<bool> Function(String line)? announce,
    bool Function()? canceled,
  ) async {
    // With nothing queued there is nothing to go after, and every mode starts
    // the tracks.
    final mode = r.mode == PlayMode.replace || !_player.snapshot().hasQueue
        ? PlayMode.replace
        : r.mode;
    final line = _playLine(r, mode);
    final goOn = await announce?.call(line) ?? true;
    if (!goOn || (canceled?.call() ?? false)) return const VoiceRun.canceled();

    final outcome = await _executor.run(
      PlayAction(id, tracks: r.tracks, mode: mode, shuffle: r.shuffle),
    );
    // The person asked for this themselves, so the assistant is not told it
    // failed.
    _executor.forgetFailure(id);
    if (outcome != null && !outcome.ok) {
      return VoiceRun(
        line: "I couldn't play that.",
        label: outcome.label,
        ok: false,
      );
    }
    return VoiceRun(
      line: line,
      label: _playLabel(r, mode),
      startedPlayback: true,
    );
  }

  String _playLine(VoiceResolution r, PlayMode mode) {
    final what = _what(r);
    final shuffling = r.shuffle && mode == PlayMode.replace;
    final verb = shuffling ? 'Shuffling' : 'Playing';
    final sure = switch (mode) {
      PlayMode.replace => '$verb $what.',
      PlayMode.next => '$what plays next.',
      PlayMode.append => 'Added $what to the queue.',
    };
    if (r.confident) return sure;
    final guess = switch (mode) {
      PlayMode.replace => '$verb it.',
      PlayMode.next => 'It plays next.',
      PlayMode.append => 'Adding it to the queue.',
    };
    return 'I think you meant $what. $guess';
  }

  String _playLabel(VoiceResolution r, PlayMode mode) {
    final name = r.name;
    return switch (mode) {
      PlayMode.replace => '${r.shuffle ? 'Shuffling' : 'Playing'} $name',
      PlayMode.next => '$name plays next',
      PlayMode.append => 'Added $name to the queue',
    };
  }

  /// What was chosen, as it is said: "Munbe Vaa by A. R. Rahman".
  String _what(VoiceResolution r) {
    final name = r.subtitle.isEmpty ? r.name : '${r.name} by ${r.subtitle}';
    return switch (r.action) {
      VoiceAction.playAlbum => 'the album $name',
      VoiceAction.playPlaylist => 'the playlist $name',
      _ => name,
    };
  }

  // ---- asking which ----

  VoiceRun _ask(VoiceResolution r) {
    final question = SongQuestion(
      songs: r.tracks,
      mode: r.mode,
      shuffle: r.shuffle,
    );
    return VoiceRun(line: question.line, question: question);
  }

  // ---- the queue ----

  Future<VoiceRun> _clear(String id) async {
    final hadQueue = _player.snapshot().hasQueue;
    final outcome = await _executor.run(
      ControlAction(id, ControlKind.clearQueue),
    );
    _executor.forgetFailure(id);
    if (outcome == null) return const VoiceRun(line: '');
    if (!outcome.ok) {
      return VoiceRun(
        line: "I couldn't clear the queue.",
        label: outcome.label,
        ok: false,
      );
    }
    return VoiceRun(
      line: hadQueue ? 'Cleared the queue.' : 'The queue is already empty.',
      label: outcome.label,
    );
  }

  // ---- playlists ----

  /// Adds the track that is playing to a playlist: the Liked Songs playlist
  /// for a like (made the first time), or a playlist the person named.
  Future<VoiceRun> _add(
    VoiceResolution r, {
    required int playlistId,
    required String name,
    required bool liked,
  }) async {
    final current = _player.snapshot().current;
    if (current == null) {
      return VoiceRun(
        line: liked
            ? 'Nothing is playing to like.'
            : 'Nothing is playing to add.',
      );
    }
    var target = playlistId;
    var made = false;
    try {
      if (target <= 0) {
        target =
            await _playlists.create(name) ??
            (throw const BadResponseException());
        made = true;
      } else if (await _playlists.contains(target, current.id)) {
        return VoiceRun(line: '${current.title} is already in $name.');
      }
      await _playlists.addTrack(target, current.id);
    } on Object {
      return VoiceRun(
        line: "I couldn't add it to $name.",
        label: "Couldn't do that",
        ok: false,
      );
    }
    _playlistsChanged();
    // The player has not changed, and what Undo would do is this.
    _executor.forgetUndo();
    final String line;
    if (liked || r.confident) {
      line = 'Added ${current.title} to $name.';
    } else {
      line =
          'I think you meant the playlist $name. Added ${current.title} to it.';
    }
    final listId = target;
    final trackId = current.id;
    return VoiceRun(
      line: line,
      label: 'Added to $name',
      undo: () => _takeBack(listId, trackId, deleteList: made),
    );
  }

  Future<bool> _takeBack(
    int playlistId,
    int trackId, {
    required bool deleteList,
  }) async {
    try {
      await _playlists.removeTrack(playlistId, trackId);
      // A Liked Songs made for this like goes with it.
      if (deleteList) await _playlists.delete(playlistId);
      _playlistsChanged();
      return true;
    } on Object {
      return false;
    }
  }

  // ---- asking ----

  VoiceRun _whatIsPlaying() {
    final s = _player.snapshot();
    final current = s.current;
    if (current == null) return const VoiceRun(line: 'Nothing is playing.');
    final lead = s.playing ? 'This is' : 'Paused on';
    return VoiceRun(line: '$lead ${current.title} by ${current.artist}.');
  }
}
