import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/audio/eq_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class RecordingTarget implements EqTarget {
  bool? enabled;
  List<double>? gains;
  @override
  Future<void> setEnabled(bool value) async => enabled = value;
  @override
  Future<void> setGains(List<double> values) async => gains = values;
}

void main() {
  test('defaults to a flat, disabled equalizer', () async {
    SharedPreferences.setMockInitialValues({});
    final s = await EqStore().load();
    expect(s.enabled, isFalse);
    expect(s.preset, 'Flat');
    expect(s.gains, [0, 0, 0, 0, 0]);
  });

  test('saves and reloads settings', () async {
    SharedPreferences.setMockInitialValues({});
    final store = EqStore();
    await store.save(
      const EqSettings(
        enabled: true,
        preset: 'Custom',
        gains: [1, -2, 3, 0, 5],
      ),
    );
    final s = await EqStore().load();
    expect(s.enabled, isTrue);
    expect(s.preset, 'Custom');
    expect(s.gains, [1, -2, 3, 0, 5]);
  });

  test('a saved preset is applied without opening the sheet', () async {
    SharedPreferences.setMockInitialValues({
      'eq_enabled': true,
      'eq_preset': 'Rock',
    });
    final target = RecordingTarget();
    await restoreEqualizer(EqStore(), target);
    expect(target.enabled, isTrue);
    expect(target.gains, [5, 3, -1, 3, 5]);
  });

  test('saved gains win over the preset table', () async {
    SharedPreferences.setMockInitialValues({
      'eq_enabled': true,
      'eq_preset': 'Custom',
      'eq_gains': ['1.0', '2.0', '3.0', '4.0', '5.0'],
    });
    final target = RecordingTarget();
    await restoreEqualizer(EqStore(), target);
    expect(target.gains, [1, 2, 3, 4, 5]);
  });

  test('corrupt gains fall back to the preset', () async {
    SharedPreferences.setMockInitialValues({
      'eq_preset': 'Jazz',
      'eq_gains': ['x', '1'],
    });
    final s = await EqStore().load();
    expect(s.gains, [4, 2, -1, 2, 4]);
  });

  test('a disabled equalizer is not enabled on restore', () async {
    SharedPreferences.setMockInitialValues({'eq_enabled': false});
    final target = RecordingTarget();
    await restoreEqualizer(EqStore(), target);
    expect(target.enabled, isFalse);
  });
}
