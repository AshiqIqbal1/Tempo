import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/emergency_number.dart';

void main() {
  group('isEmergencyNumber', () {
    test('the well known emergency numbers are emergency numbers', () {
      for (final n in [
        '000',
        '112',
        '911',
        '999',
        '110',
        '119',
        '118',
        '15',
        '17',
        '18',
        '100',
        '101',
        '102',
        '108',
      ]) {
        expect(isEmergencyNumber(n), isTrue, reason: n);
      }
    });

    test('a plus does not hide one', () {
      expect(isEmergencyNumber('+112'), isTrue);
      expect(isEmergencyNumber('+911'), isTrue);
    });

    test('any short service number is kept out of direct dialing', () {
      expect(isEmergencyNumber('13 11 14'.replaceAll(' ', '')), isTrue);
      expect(isEmergencyNumber('12345'), isTrue);
      expect(isEmergencyNumber('116123'), isTrue);
    });

    test('an ordinary number is not one', () {
      for (final n in [
        '0400000111',
        '+61400000121',
        '0255500112',
        '+442079460001',
        '1300123456',
        '1234567',
      ]) {
        expect(isEmergencyNumber(n), isFalse, reason: n);
      }
    });

    test('a number that only ends like one is not one', () {
      expect(isEmergencyNumber('0255550112'), isFalse);
      expect(isEmergencyNumber('0400000000'), isFalse);
      expect(isEmergencyNumber('+61000000000'), isFalse);
    });
  });
}
