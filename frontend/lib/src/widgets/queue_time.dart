import 'package:tempo/src/models/track.dart';

/// How long [tracks] play for, as "33 min": the lengths added up and rounded
/// to whole minutes, never below one. Null when there is nothing to add up or
/// any song has no length, since a total that leaves one out would be wrong.
String? queueMinutesLabel(Iterable<TrackModel> tracks) {
  var seconds = 0.0;
  var count = 0;
  for (final track in tracks) {
    if (track.duration <= 0) return null;
    seconds += track.duration;
    count++;
  }
  if (count == 0) return null;
  final minutes = (seconds / Duration.secondsPerMinute).round();
  return '${minutes < 1 ? 1 : minutes} min';
}
