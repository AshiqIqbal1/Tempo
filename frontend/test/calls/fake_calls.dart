import 'package:tempo/src/calls/contacts_port.dart';
import 'package:tempo/src/calls/dialer_port.dart';

/// [ContactsPort] for tests, in the style of the voice fakes.
class FakeContacts implements ContactsPort {
  FakeContacts(this.current, {this.list = const []});

  ContactsStatus current;

  /// What a prompt turns the status into.
  ContactsStatus answer = ContactsStatus.granted;
  List<ContactEntry> list;

  /// When set, [read] throws it.
  Object? readError;
  int requests = 0;
  int statusChecks = 0;
  int settingsOpened = 0;
  int reads = 0;

  @override
  Future<ContactsStatus> status() async {
    statusChecks++;
    return current;
  }

  @override
  Future<ContactsStatus> request() async {
    requests++;
    if (current == ContactsStatus.permanentlyDenied) return current;
    current = answer;
    return current;
  }

  @override
  Future<void> openSettings() async => settingsOpened++;

  @override
  Future<List<ContactEntry>> read() async {
    reads++;
    final error = readError;
    if (error != null) throw error;
    return list;
  }
}

/// [DialerPort] for tests.
class FakeDialer implements DialerPort {
  FakeDialer({this.canCall = true, this.region = 'AU'});

  bool canCall;
  String? region;

  /// When set, [dial] throws it.
  Object? dialError;
  final dialed = <String>[];

  @override
  Future<bool> canPlaceCalls() async => canCall;

  @override
  Future<String?> homeRegion() async => region;

  @override
  Future<void> dial(String number) async {
    final error = dialError;
    if (error != null) throw error;
    dialed.add(number);
  }
}
