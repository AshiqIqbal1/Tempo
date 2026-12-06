import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/region_code.dart';

void main() {
  group('the calling code of a home region', () {
    test('a few regions people live in', () {
      expect(callingCodeForRegion('AU'), '61');
      expect(callingCodeForRegion('GB'), '44');
      expect(callingCodeForRegion('IN'), '91');
      expect(callingCodeForRegion('LK'), '94');
      expect(callingCodeForRegion('AE'), '971');
      expect(callingCodeForRegion('SA'), '966');
      expect(callingCodeForRegion('SG'), '65');
      expect(callingCodeForRegion('MY'), '60');
      expect(callingCodeForRegion('NZ'), '64');
      expect(callingCodeForRegion('DE'), '49');
      expect(callingCodeForRegion('FR'), '33');
      expect(callingCodeForRegion('JP'), '81');
      expect(callingCodeForRegion('CN'), '86');
      expect(callingCodeForRegion('ZA'), '27');
      expect(callingCodeForRegion('BR'), '55');
      expect(callingCodeForRegion('PN'), '64');
    });

    test('the North American plan shares one code', () {
      expect(callingCodeForRegion('US'), '1');
      expect(callingCodeForRegion('CA'), '1');
      expect(callingCodeForRegion('JM'), '1');
    });

    test('Russia and Kazakhstan share 7', () {
      expect(callingCodeForRegion('RU'), '7');
      expect(callingCodeForRegion('KZ'), '7');
    });

    test('case does not matter and spaces are ignored', () {
      expect(callingCodeForRegion('au'), '61');
      expect(callingCodeForRegion(' Au '), '61');
    });

    test('no region, or one that is not known, gives no code', () {
      expect(callingCodeForRegion(null), isNull);
      expect(callingCodeForRegion(''), isNull);
      expect(callingCodeForRegion('A'), isNull);
      expect(callingCodeForRegion('AUS'), isNull);
      expect(callingCodeForRegion('ZZ'), isNull);
      expect(callingCodeForRegion('XX'), isNull);
    });

    test('every code is digits only, as the number cleaner expects', () {
      for (final entry in regionCallingCodes.entries) {
        expect(entry.key, matches(RegExp(r'^[A-Z]{2}$')), reason: entry.key);
        expect(
          entry.value,
          matches(RegExp(r'^[1-9][0-9]{0,3}$')),
          reason: entry.key,
        );
      }
    });

    test('the table covers the usual regions', () {
      expect(regionCallingCodes.length, greaterThan(200));
    });
  });
}
