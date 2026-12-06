import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/models/json.dart';

/// What the server's command reader says a sentence means.
enum VoiceAction {
  playSong('play_song'),
  playAlbum('play_album'),
  playArtist('play_artist'),
  playPlaylist('play_playlist'),
  playNext('play_next'),
  addToQueue('add_to_queue'),
  clearQueue('clear_queue'),
  like('like'),
  addToPlaylist('add_to_playlist'),
  whatIsPlaying('what_is_playing'),

  /// Two or three songs are as near as each other: the tracks are the songs to
  /// ask about, and none of them is played yet.
  chooseSong('choose_song');

  const VoiceAction(this.serverName);

  /// The name the server uses for it.
  final String serverName;

  static VoiceAction? byServerName(Object? name) {
    for (final action in values) {
      if (action.serverName == name) return action;
    }
    return null;
  }

  /// The action starts or queues tracks the server sent. A question
  /// ([chooseSong]) has tracks too, but they are to pick from, not to start.
  bool get hasTracks => switch (this) {
    playSong ||
    playAlbum ||
    playArtist ||
    playPlaylist ||
    playNext ||
    addToQueue => true,
    _ => false,
  };
}

/// A sentence the server could read without the model: what to do, what it
/// chose, and how sure it is.
///
/// The server only reads. The app does the action, and says what was chosen.
class VoiceResolution {
  const VoiceResolution({
    required this.action,
    required this.confident,
    this.confidence = 0,
    this.runnerUp = 0,
    this.name = '',
    this.subtitle = '',
    this.mode = PlayMode.replace,
    this.shuffle = false,
    this.tracks = const [],
    this.total = 0,
    this.playlistId = 0,
  });

  final VoiceAction action;

  /// The server is sure enough to act without hedging. When false the app
  /// still acts, and says it is a guess.
  final bool confident;

  /// 0 to 100.
  final int confidence;

  /// The best score of another thing, 0 to 100.
  final int runnerUp;

  /// What it chose, as the library writes it: a title, an album, an artist or
  /// a playlist.
  final String name;

  /// The artist of a song or an album.
  final String subtitle;
  final PlayMode mode;
  final bool shuffle;

  /// What to play or queue.
  final List<AssistantCard> tracks;

  /// How many there are in all, which may be more than [tracks] holds.
  final int total;

  /// The playlist to play or to add to. 0 for a like when the person has no
  /// Liked Songs playlist yet.
  final int playlistId;

  /// The meaning of the server's answer, or null when there is nothing for the
  /// app to do: the server did not match the sentence, the action is one this
  /// version does not know, or the answer lacks what the action needs. The
  /// sentence then goes to the assistant.
  static VoiceResolution? tryParse(Object? json) {
    if (json is! Map<String, dynamic> || json['match'] != true) return null;
    final action = VoiceAction.byServerName(json['action']);
    if (action == null) return null;
    final tracks = AssistantCard.parseList(json['tracks']);
    final playlistId = readInt(json, 'playlist_id') ?? 0;
    if (action.hasTracks && tracks.isEmpty) return null;
    // A question about one song is no question: it is left to the assistant.
    if (action == VoiceAction.chooseSong && tracks.length < 2) return null;
    if (action == VoiceAction.addToPlaylist && playlistId <= 0) return null;
    return VoiceResolution(
      action: action,
      confident: json['confident'] == true,
      confidence: (readInt(json, 'confidence') ?? 0).clamp(0, 100),
      runnerUp: (readInt(json, 'runner_up') ?? 0).clamp(0, 100),
      name: readString(json, 'name', ''),
      subtitle: readString(json, 'subtitle', ''),
      mode: switch (json['mode']) {
        'next' => PlayMode.next,
        'append' => PlayMode.append,
        _ => PlayMode.replace,
      },
      shuffle: json['shuffle'] == true,
      tracks: tracks,
      total: readInt(json, 'total') ?? tracks.length,
      playlistId: playlistId,
    );
  }
}
