import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/contacts_port.dart';
import 'package:tempo/src/calls/device_calls.dart';
import 'package:tempo/src/calls/dialer_port.dart';

import 'fake_calls.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(callsChannelName);
  final seen = <MethodCall>[];

  void answer(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) {
          seen.add(call);
          return handler(call);
        });
  }

  setUp(seen.clear);
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('the channel name', () {
    test('matches the one MainActivity registers', () {
      expect(callsChannelName, 'io.github.ashiqiqbal1.tempo/calls');
    });
  });

  group('DeviceContacts.read', () {
    test('turns the native rows into entries', () async {
      answer(
        (_) async => [
          {
            'name': 'Mum',
            'nickname': 'Mama',
            'numbers': [
              {'number': '+61 400 000 000', 'label': 'mobile', 'primary': true},
              {'number': '02 5550 0000', 'label': 'home', 'primary': false},
            ],
          },
          {
            'name': 'Dan Smith',
            'numbers': [
              {'number': '0400 111 222', 'label': 'work'},
            ],
          },
        ],
      );
      final list = await DeviceContacts(
        permission: _FixedPermission(ContactsStatus.granted),
      ).read();
      expect(seen.single.method, 'readContacts');
      expect(list, hasLength(2));
      expect(list[0].displayName, 'Mum');
      expect(list[0].nickname, 'Mama');
      expect(list[0].numbers, hasLength(2));
      expect(list[0].numbers[0].number, '+61 400 000 000');
      expect(list[0].numbers[0].label, 'mobile');
      expect(list[0].numbers[0].isPrimary, isTrue);
      expect(list[0].numbers[1].isPrimary, isFalse);
      expect(list[1].nickname, isNull);
      expect(list[1].numbers.single.isPrimary, isFalse);
    });

    test('drops rows with no name or no number, and blank labels', () async {
      answer(
        (_) async => [
          {
            'name': '',
            'numbers': [
              {'number': '1', 'label': 'mobile'},
            ],
          },
          {'name': 'No Number', 'numbers': []},
          {
            'name': 'Kept',
            'numbers': [
              {'number': '', 'label': 'mobile'},
              {'number': '0400', 'label': '  '},
            ],
          },
          'junk',
          {'name': 5},
        ],
      );
      final list = await DeviceContacts(
        permission: _FixedPermission(ContactsStatus.granted),
      ).read();
      expect(list.map((c) => c.displayName), ['Kept']);
      expect(list.single.numbers.single.number, '0400');
      expect(list.single.numbers.single.label, isNull);
    });

    test('a null or odd reply is an empty list', () async {
      answer((_) async => null);
      final contacts = DeviceContacts(
        permission: _FixedPermission(ContactsStatus.granted),
      );
      expect(await contacts.read(), isEmpty);
      answer((_) async => 'nope');
      expect(await contacts.read(), isEmpty);
    });

    test('a native failure is a ContactsUnreadable with no detail', () async {
      answer((_) async {
        throw PlatformException(
          code: 'read_failed',
          message: 'Mum +61400000000',
          details: 'Mum',
        );
      });
      final contacts = DeviceContacts(
        permission: _FixedPermission(ContactsStatus.granted),
      );
      await expectLater(contacts.read(), throwsA(isA<ContactsUnreadable>()));
      try {
        await contacts.read();
      } on ContactsUnreadable catch (e) {
        expect('$e', isNot(contains('Mum')));
        expect('$e', isNot(contains('400')));
      }
    });

    test('a missing native side is also ContactsUnreadable', () async {
      // No handler registered: MissingPluginException.
      final contacts = DeviceContacts(
        permission: _FixedPermission(ContactsStatus.granted),
      );
      await expectLater(contacts.read(), throwsA(isA<ContactsUnreadable>()));
    });
  });

  group('DeviceContacts permission', () {
    test('status, request and settings go to the permission source', () async {
      final p = _FixedPermission(ContactsStatus.denied);
      final c = DeviceContacts(permission: p);
      expect(await c.status(), ContactsStatus.denied);
      p.after = ContactsStatus.granted;
      expect(await c.request(), ContactsStatus.granted);
      await c.openSettings();
      expect(p.settings, 1);
    });
  });

  group('DeviceDialer', () {
    test('canPlaceCalls asks the native side', () async {
      answer((_) async => true);
      expect(await const DeviceDialer().canPlaceCalls(), isTrue);
      expect(seen.single.method, 'canPlaceCalls');
      answer((_) async => false);
      expect(await const DeviceDialer().canPlaceCalls(), isFalse);
    });

    test('canPlaceCalls is false on any failure', () async {
      answer((_) async => throw PlatformException(code: 'x'));
      expect(await const DeviceDialer().canPlaceCalls(), isFalse);
    });

    test('homeRegion is upper case two letters or null', () async {
      answer((_) async => 'au');
      expect(await const DeviceDialer().homeRegion(), 'AU');
      answer((_) async => '');
      expect(await const DeviceDialer().homeRegion(), isNull);
      answer((_) async => 'AUS');
      expect(await const DeviceDialer().homeRegion(), isNull);
      answer((_) async => null);
      expect(await const DeviceDialer().homeRegion(), isNull);
      answer((_) async => throw PlatformException(code: 'x'));
      expect(await const DeviceDialer().homeRegion(), isNull);
    });

    test('dial sends only the number to the native side', () async {
      answer((_) async => true);
      await const DeviceDialer().dial('+61400000000');
      expect(seen.single.method, 'dial');
      expect(seen.single.arguments, {'number': '+61400000000'});
    });

    test('dial refuses anything but digits and a leading plus', () async {
      answer((_) async => true);
      for (final bad in [
        '',
        '+',
        '*123#',
        '123#',
        '0400,1',
        '0400;1',
        '04 00',
        '+61+400',
        '61400+',
        'abc',
        '0400p1',
        '+61400000000\n',
      ]) {
        await expectLater(
          const DeviceDialer().dial(bad),
          throwsA(isA<DialerUnavailable>()),
          reason: 'refused: ${bad.replaceAll('\n', r'\n')}',
        );
      }
      expect(seen, isEmpty, reason: 'nothing reached the native side');
    });

    test('a native refusal is DialerUnavailable with no detail', () async {
      answer((_) async {
        throw PlatformException(code: 'no_dialer', message: '+61400000000');
      });
      try {
        await const DeviceDialer().dial('+61400000000');
        fail('should throw');
      } on DialerUnavailable catch (e) {
        expect('$e', isNot(contains('400')));
      }
    });

    test('a false reply from the native side is DialerUnavailable', () async {
      answer((_) async => false);
      await expectLater(
        const DeviceDialer().dial('0400'),
        throwsA(isA<DialerUnavailable>()),
      );
    });
  });

  group('DeviceDialer, placing a call directly', () {
    test('callDirect sends only the number to the native side', () async {
      answer((_) async => true);
      await const DeviceDialer().callDirect('+61400000000');
      expect(seen.single.method, 'callDirect');
      expect(seen.single.arguments, {'number': '+61400000000'});
    });

    test('callDirect refuses anything but digits and a leading plus', () async {
      answer((_) async => true);
      for (final bad in ['', '+', '*123#', '123#', '0400,1', '0400;1', 'abc']) {
        await expectLater(
          const DeviceDialer().callDirect(bad),
          throwsA(isA<DialerUnavailable>()),
          reason: 'refused: $bad',
        );
      }
      expect(seen, isEmpty);
    });

    test('callDirect never sends an emergency number', () async {
      answer((_) async => true);
      for (final n in ['000', '112', '911', '+112', '999']) {
        await expectLater(
          const DeviceDialer().callDirect(n),
          throwsA(isA<DialerUnavailable>()),
          reason: n,
        );
      }
      expect(seen, isEmpty, reason: 'nothing reached the native side');
    });

    test('a native refusal is DialerUnavailable with no detail', () async {
      answer((_) async {
        throw PlatformException(code: 'denied', message: '+61400000000');
      });
      try {
        await const DeviceDialer().callDirect('+61400000000');
        fail('should throw');
      } on DialerUnavailable catch (e) {
        expect('$e', isNot(contains('400')));
      }
    });

    test(
      'a false reply or a missing native side is DialerUnavailable',
      () async {
        answer((_) async => false);
        await expectLater(
          const DeviceDialer().callDirect('0400000000'),
          throwsA(isA<DialerUnavailable>()),
        );
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        await expectLater(
          const DeviceDialer().callDirect('0400000000'),
          throwsA(isA<DialerUnavailable>()),
        );
      },
    );

    test(
      'the permission is the phone call permission, asked on request',
      () async {
        final p = _FixedCallPermission(false)..after = true;
        final dialer = DeviceDialer(callPermission: p);
        expect(await dialer.canCallDirectly(), isFalse);
        expect(p.requests, 0, reason: 'looking never asks');
        expect(await dialer.requestCallPermission(), isTrue);
        expect(p.requests, 1);
        expect(await dialer.canCallDirectly(), isTrue);
      },
    );

    test('a permission source that fails is a no', () async {
      final dialer = DeviceDialer(callPermission: _BrokenCallPermission());
      expect(await dialer.canCallDirectly(), isFalse);
      expect(await dialer.requestCallPermission(), isFalse);
    });
  });

  group('the fakes', () {
    test('FakeContacts follows the permission like FakeMic', () async {
      final c = FakeContacts(ContactsStatus.denied);
      expect(await c.request(), ContactsStatus.granted);
      final p = FakeContacts(ContactsStatus.permanentlyDenied);
      expect(await p.request(), ContactsStatus.permanentlyDenied);
    });

    test('FakeDialer records the number', () async {
      final d = FakeDialer();
      await d.dial('+1');
      expect(d.dialed, ['+1']);
    });
  });

  group('ContactNumber', () {
    test('has only the fields the query reads', () {
      const n = ContactNumber(number: '1', label: 'mobile', isPrimary: true);
      expect(n.number, '1');
      const e = ContactEntry(displayName: 'A', numbers: [n]);
      expect(e.nickname, isNull);
    });
  });
}

class _FixedPermission implements ContactsPermission {
  _FixedPermission(this.now);
  ContactsStatus now;
  ContactsStatus? after;
  int settings = 0;

  @override
  Future<ContactsStatus> status() async => now;

  @override
  Future<ContactsStatus> request() async => now = after ?? now;

  @override
  Future<void> openSettings() async => settings++;
}

class _FixedCallPermission implements PhoneCallPermission {
  _FixedCallPermission(this.now);
  bool now;
  bool? after;
  int requests = 0;

  @override
  Future<bool> granted() async => now;

  @override
  Future<bool> request() async {
    requests++;
    return now = after ?? now;
  }
}

class _BrokenCallPermission implements PhoneCallPermission {
  @override
  Future<bool> granted() async => throw StateError('no');

  @override
  Future<bool> request() async => throw StateError('no');
}
