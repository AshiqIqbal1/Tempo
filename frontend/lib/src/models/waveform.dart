/// Number of peak values in a waveform. The server always sends this many.
const int kWaveformPoints = 120;

/// What the app can do with a track's waveform.
enum WaveformStatus {
  /// The peaks are here; draw them.
  ready,

  /// The server is still analysing the track; ask again shortly.
  pending,

  /// There are no peaks and none are coming (the file could not be decoded,
  /// ffmpeg is missing, or the track is gone). Show the plain seek bar.
  unavailable,
}

/// The server's answer for `GET /api/v1/tracks/{id}/waveform`.
class Waveform {
  const Waveform._(this.status, this.peaks);

  /// Peaks are present only when [status] is [WaveformStatus.ready].
  const Waveform.ready(List<int> peaks) : this._(WaveformStatus.ready, peaks);

  static const pending = Waveform._(WaveformStatus.pending, null);
  static const unavailable = Waveform._(WaveformStatus.unavailable, null);

  final WaveformStatus status;

  /// [kWaveformPoints] values from 0 to 255, or null.
  final List<int>? peaks;

  /// Reads an answer body. Anything that is not a usable waveform, including
  /// a ready answer with the wrong number of peaks, becomes [unavailable], so
  /// a bad answer never breaks the player.
  static Waveform parse(Object? body) {
    if (body is! Map) return unavailable;
    return switch (body['status']) {
      'pending' => pending,
      'ready' => _parseReady(body['peaks']),
      _ => unavailable,
    };
  }

  static Waveform _parseReady(Object? raw) {
    if (raw is! List || raw.length != kWaveformPoints) return unavailable;
    final peaks = <int>[];
    for (final v in raw) {
      if (v is! int || v < 0 || v > 255) return unavailable;
      peaks.add(v);
    }
    return Waveform.ready(peaks);
  }
}
