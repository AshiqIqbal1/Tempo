/// "1 track", "3 tracks". Pass [plural] for words that do not just add an s.
String countLabel(int n, String singular, [String? plural]) =>
    '$n ${n == 1 ? singular : (plural ?? '${singular}s')}';

/// A play time: "1:05", or "1:02:03" past an hour. Never negative.
String clockLabel(Duration d) {
  final total = d.isNegative ? 0 : d.inSeconds;
  final hours = total ~/ Duration.secondsPerHour;
  final minutes =
      (total % Duration.secondsPerHour) ~/ Duration.secondsPerMinute;
  final seconds = total % Duration.secondsPerMinute;
  final ss = seconds.toString().padLeft(2, '0');
  if (hours == 0) return '$minutes:$ss';
  return '$hours:${minutes.toString().padLeft(2, '0')}:$ss';
}
