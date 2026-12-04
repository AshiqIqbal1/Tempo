import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Preset EQ profiles: name -> band gains in dB.
// 5-band: 60Hz, 230Hz, 910Hz, 3.6kHz, 14kHz
const eqPresets = <String, List<double>>{
  'Flat': [0, 0, 0, 0, 0],
  'Bass Boost': [6, 4, 0, 0, 0],
  'Treble Boost': [0, 0, 0, 4, 6],
  'Rock': [5, 3, -1, 3, 5],
  'Pop': [-1, 2, 5, 2, -1],
  'Jazz': [4, 2, -1, 2, 4],
  'Classical': [4, 2, 0, 2, 4],
  'Hip Hop': [5, 4, 0, 1, 3],
  'R&B': [3, 5, 2, -1, 3],
  'Electronic': [5, 3, 0, 2, 5],
  'Vocal': [-2, 0, 4, 3, -1],
};

const eqBandCount = 5;

class EqSettings {
  final bool enabled;
  final String preset;
  final List<double> gains;

  const EqSettings({
    this.enabled = false,
    this.preset = 'Flat',
    this.gains = const [0, 0, 0, 0, 0],
  });
}

/// Persists the equalizer settings.
class EqStore {
  Future<EqSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final preset = prefs.getString('eq_preset') ?? 'Flat';
    final saved = prefs.getStringList('eq_gains');
    List<double>? gains;
    if (saved != null && saved.length == eqBandCount) {
      final parsed = saved.map(double.tryParse).toList();
      if (!parsed.contains(null)) gains = parsed.cast<double>();
    }
    return EqSettings(
      enabled: prefs.getBool('eq_enabled') ?? false,
      preset: preset,
      gains: gains ?? List.of(eqPresets[preset] ?? eqPresets['Flat']!),
    );
  }

  Future<void> save(EqSettings s) async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.setBool('eq_enabled', s.enabled),
      prefs.setString('eq_preset', s.preset),
      prefs.setStringList(
        'eq_gains',
        s.gains.map((g) => g.toString()).toList(),
      ),
    ]);
  }
}

final eqStoreProvider = Provider<EqStore>((ref) => EqStore());

/// Where equalizer settings are applied (the device equalizer in the app).
abstract class EqTarget {
  Future<void> setEnabled(bool value);
  Future<void> setGains(List<double> values);
}

class AndroidEqTarget implements EqTarget {
  AndroidEqTarget(this._eq);
  final AndroidEqualizer _eq;

  @override
  Future<void> setEnabled(bool value) => _eq.setEnabled(value);

  @override
  Future<void> setGains(List<double> values) async {
    // The device equalizer only exists once audio has been loaded.
    final params = await _eq.parameters.timeout(const Duration(seconds: 3));
    final bands = params.bands;
    for (var i = 0; i < bands.length && i < values.length; i++) {
      await bands[i].setGain(values[i]);
    }
  }
}

/// Applies the saved equalizer settings to [target].
Future<void> restoreEqualizer(EqStore store, EqTarget target) async {
  final s = await store.load();
  await target.setEnabled(s.enabled);
  await target.setGains(s.gains);
}
