import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/calls/fold.dart';

/// "Did you mean A or B?": two or three songs that are as near what was said
/// as each other, asked about instead of one being chosen for the person.
///
/// The server finds them (`choose_song`); the app shows them as choice cards,
/// says the question, and reads the next sentence as the answer.
class SongQuestion {
  const SongQuestion({
    required this.songs,
    required this.mode,
    this.shuffle = false,
  });

  /// The songs to pick from, best first.
  final List<AssistantCard> songs;

  /// How the song that is picked joins the queue.
  final PlayMode mode;
  final bool shuffle;

  /// The question, as it is shown and said.
  String get line => 'Did you mean ${_join(_names(songs))}?';
}

String _join(List<String> names) => names.length < 2
    ? names.join()
    : '${names.take(names.length - 1).join(', ')} or ${names.last}';

/// How each song is named in the question: by its title alone when that tells
/// them apart, else by its whole title, else with the artist as well ("Hello
/// by Adele").
List<String> _names(List<AssistantCard> songs) {
  final plain = [for (final s in songs) _withoutNote(s.title)];
  if (_distinct(plain)) return plain;
  final whole = [for (final s in songs) s.title.trim()];
  if (_distinct(whole)) return whole;
  return [for (final s in songs) '${s.title.trim()} by ${_lead(s.artist)}'];
}

bool _distinct(List<String> names) =>
    {for (final n in names) foldText(n)}.length == names.length;

/// The title without the note a library writes after it: "(From "Retro")",
/// "[Live]", " - From "Maryan"".
String _withoutNote(String title) {
  final bare = title
      .replaceFirst(RegExp(r'\s*[(\[].*$'), '')
      .replaceFirst(RegExp(r'\s+[-\u2013\u2014|\uFF5C]\s+.*$'), '')
      .trim();
  return bare.isEmpty ? title.trim() : bare;
}

/// The lead artist of "A/B/C".
String _lead(String artist) => artist.split('/').first.trim();

/// What a sentence said to "Did you mean A or B?" is.
sealed class SongAnswer {
  const SongAnswer();
}

/// Song number [index], counted from 0.
final class PickedSong extends SongAnswer {
  const PickedSong(this.index);

  final int index;
}

/// None of them.
final class NoSong extends SongAnswer {
  const NoSong();
}

/// Neither: a new sentence, to be read as it always is.
final class NotAnAnswer extends SongAnswer {
  const NotAnAnswer();
}

// Folded text has no apostrophes, so "don't" is "dont".
const _none = <String>{
  'none',
  'none of these',
  'none of them',
  'none of those',
  'neither',
  'neither one',
  'no',
  'nope',
  'nah',
  'cancel',
  'never mind',
  'nevermind',
  'nothing',
  'not those',
  'not these',
  'no thanks',
  'no thank you',
  'forget it',
};

const _places = <String, int>{
  'first': 0,
  '1st': 0,
  '1': 0,
  'second': 1,
  '2nd': 1,
  '2': 1,
  'third': 2,
  '3rd': 2,
  '3': 2,
};

const _counts = <String, int>{'one': 0, 'two': 1, 'three': 2};

/// Words that say nothing about which one.
const _fillers = <String>{
  'the',
  'a',
  'please',
  'play',
  'number',
  'option',
  'choice',
  'one',
  'song',
  'track',
  'by',
  'i',
  'mean',
  'meant',
  'want',
  'it',
  'is',
  'that',
  'this',
};

/// What [said] answers to a question about [songs]: a place ("the second
/// one", "last", "2"), the words of a title or of its artist ("netru illatha",
/// "the one by adele"), none of them, or nothing that is an answer. Words that
/// fit several songs, or none, pick nothing, and the sentence goes on as a new
/// one. A "play" in front is not a new request: "play the first one" picks.
SongAnswer readSongAnswer(String said, List<AssistantCard> songs) {
  var words = foldWords(said);
  if (words.isEmpty || songs.isEmpty) return const NotAnAnswer();
  if (_none.contains(words.join(' '))) return const NoSong();

  // By place: "the second one", "last", "2", or a count on its own, "number
  // two". A count only counts when it is the whole answer, since "one" is
  // also a filler ("the second one").
  final places = <int>{};
  final counts = <int>{};
  var onlyPlace = true;
  for (final w in words) {
    if (w == 'last') {
      places.add(songs.length - 1);
    } else if (_places.containsKey(w)) {
      places.add(_places[w]!);
    } else if (_counts.containsKey(w)) {
      counts.add(_counts[w]!);
    } else if (!_fillers.contains(w)) {
      onlyPlace = false;
    }
  }
  final at = places.isNotEmpty ? places : counts;
  if (onlyPlace && at.length == 1) {
    final i = at.single;
    return i >= 0 && i < songs.length ? PickedSong(i) : const NotAnAnswer();
  }
  if (onlyPlace && at.isNotEmpty) return const NotAnAnswer();

  // By the words of a title or of its artist.
  words = [
    for (final w in words)
      if (!_fillers.contains(w)) w,
  ];
  if (words.isEmpty) return const NotAnAnswer();
  int? found;
  for (var i = 0; i < songs.length; i++) {
    final has = {...foldWords(songs[i].title), ...foldWords(songs[i].artist)};
    if (words.every(has.contains)) {
      if (found != null) return const NotAnAnswer();
      found = i;
    }
  }
  return found == null ? const NotAnAnswer() : PickedSong(found);
}
