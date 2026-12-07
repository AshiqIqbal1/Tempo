import 'dart:async';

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

  /// When set, [read] waits for it, as a slow phone book would.
  Completer<void>? readGate;

  /// When set, [openSettings] waits for it, as the phone's Settings do.
  Completer<void>? settingsGate;

  /// When set, [status] waits for it.
  Completer<void>? statusGate;
  int requests = 0;
  int statusChecks = 0;
  int settingsOpened = 0;
  int reads = 0;

  @override
  Future<ContactsStatus> status() async {
    statusChecks++;
    await statusGate?.future;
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
  Future<void> openSettings() async {
    await settingsGate?.future;
    settingsOpened++;
  }

  @override
  Future<List<ContactEntry>> read() async {
    reads++;
    await readGate?.future;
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

  /// How many times the phone was asked whether it can place calls.
  int placeChecks = 0;

  /// When set, [canPlaceCalls] waits for it.
  Completer<void>? placeGate;

  /// When set, [homeRegion] waits for it.
  Completer<void>? regionGate;

  /// When set, [dial] waits for it before it opens.
  Completer<void>? dialGate;

  /// When set, [dial] throws it.
  Object? dialError;
  final dialed = <String>[];

  /// Whether the Phone permission is allowed now. A prompt turns it into
  /// [permissionAnswer], as Android does.
  bool callAllowed = false;
  bool permissionAnswer = true;
  int permissionRequests = 0;

  /// When set, [callDirect] waits for it before it places the call.
  Completer<void>? callGate;

  /// When set, [callDirect] throws it.
  Object? callError;

  /// The numbers [callDirect] was given and placed a call to.
  final called = <String>[];

  @override
  Future<bool> canPlaceCalls() async {
    placeChecks++;
    await placeGate?.future;
    return canCall;
  }

  @override
  Future<String?> homeRegion() async {
    await regionGate?.future;
    return region;
  }

  @override
  Future<void> dial(String number) async {
    await dialGate?.future;
    final error = dialError;
    if (error != null) throw error;
    dialed.add(number);
  }

  /// When set, [canCallDirectly] waits for it before it answers.
  Completer<void>? directGate;

  @override
  Future<bool> canCallDirectly() async {
    await directGate?.future;
    return callAllowed;
  }

  @override
  Future<bool> requestCallPermission() async {
    permissionRequests++;
    callAllowed = permissionAnswer;
    return callAllowed;
  }

  @override
  Future<void> callDirect(String number) async {
    await callGate?.future;
    final error = callError;
    if (error != null) throw error;
    called.add(number);
  }
}

// Every name and number here is made up.

ContactEntry contactEntry(
  String name,
  List<ContactNumber> numbers, {
  String? nickname,
}) => ContactEntry(displayName: name, nickname: nickname, numbers: numbers);

const mobile = 'Mobile';

/// A phone book of made-up people, one for each way a call can go.
final phoneBook = [
  contactEntry('Mum', const [
    ContactNumber(number: '0400 000 111', label: mobile),
    ContactNumber(number: '02 5550 0112', label: 'Home'),
    ContactNumber(number: '02 5550 0113', label: 'Work'),
  ]),
  contactEntry('Dad', const [
    ContactNumber(number: '+61 400 000 121', label: mobile),
  ]),
  contactEntry('John Adams', const [ContactNumber(number: '0400 000 131')]),
  contactEntry('John Baker', const [ContactNumber(number: '0400 000 132')]),
  contactEntry('John Chen', const [ContactNumber(number: '0400 000 133')]),
  contactEntry('Aunt Beatrix', const [
    ContactNumber(number: '+44 20 7946 0001', label: mobile),
  ]),
  contactEntry('Dr Okafor', const [
    ContactNumber(number: '*21*0400000141#', label: mobile),
  ]),
  contactEntry('Dan Smith', const [
    ContactNumber(number: '0400 000 151', label: mobile),
  ]),
  contactEntry('Sam Lee', const [
    ContactNumber(number: '0400 000 161', label: mobile),
    ContactNumber(number: '0400 000 162', label: mobile),
  ]),
  contactEntry('Priya', const [
    ContactNumber(number: '0400 000 171', label: 'Work'),
    ContactNumber(number: '0400 000 172', label: 'Home'),
  ]),
];
