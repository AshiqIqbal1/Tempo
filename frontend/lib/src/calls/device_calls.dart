import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'contacts_port.dart';
import 'dialer_port.dart';
import 'emergency_number.dart';

/// The method channel `MainActivity` registers. Keep in step with
/// `CallsChannel.kt`.
const callsChannelName = 'io.github.ashiqiqbal1.tempo/calls';

const _channel = MethodChannel(callsChannelName);

/// [ContactsPermission] over `permission_handler`.
class PermissionHandlerContacts implements ContactsPermission {
  const PermissionHandlerContacts();

  ContactsStatus _map(PermissionStatus s) => s.isGranted
      ? ContactsStatus.granted
      : s.isPermanentlyDenied
      ? ContactsStatus.permanentlyDenied
      : ContactsStatus.denied;

  @override
  Future<ContactsStatus> status() async =>
      _map(await Permission.contacts.status);

  @override
  Future<ContactsStatus> request() async =>
      _map(await Permission.contacts.request());

  @override
  Future<void> openSettings() async {
    await openAppSettings();
  }
}

/// [ContactsPort] over the in-repo Kotlin channel.
class DeviceContacts implements ContactsPort {
  const DeviceContacts({this.permission = const PermissionHandlerContacts()});

  final ContactsPermission permission;

  @override
  Future<ContactsStatus> status() => permission.status();

  @override
  Future<ContactsStatus> request() => permission.request();

  @override
  Future<void> openSettings() => permission.openSettings();

  @override
  Future<List<ContactEntry>> read() async {
    final Object? raw;
    try {
      raw = await _channel.invokeMethod<Object?>('readContacts');
    } on Object {
      // Never carry the platform message: it could hold a name or number.
      throw const ContactsUnreadable();
    }
    if (raw is! List) return const [];
    final out = <ContactEntry>[];
    for (final row in raw) {
      final entry = _entry(row);
      if (entry != null) out.add(entry);
    }
    return out;
  }

  ContactEntry? _entry(Object? row) {
    if (row is! Map) return null;
    final name = row['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final numbers = <ContactNumber>[];
    final rawNumbers = row['numbers'];
    if (rawNumbers is List) {
      for (final n in rawNumbers) {
        if (n is! Map) continue;
        final number = n['number'];
        if (number is! String || number.trim().isEmpty) continue;
        final label = n['label'];
        numbers.add(
          ContactNumber(
            number: number,
            label: label is String && label.trim().isNotEmpty
                ? label.trim()
                : null,
            isPrimary: n['primary'] == true,
          ),
        );
      }
    }
    if (numbers.isEmpty) return null;
    final nick = row['nickname'];
    return ContactEntry(
      displayName: name,
      nickname: nick is String && nick.trim().isNotEmpty ? nick : null,
      numbers: numbers,
    );
  }
}

/// [PhoneCallPermission] over `permission_handler`. Only `CALL_PHONE` is in
/// the manifest, so it is the only one of the phone group that is asked.
class PermissionHandlerPhoneCall implements PhoneCallPermission {
  const PermissionHandlerPhoneCall();

  @override
  Future<bool> granted() async => (await Permission.phone.status).isGranted;

  @override
  Future<bool> request() async => (await Permission.phone.request()).isGranted;
}

final _dialable = RegExp(r'^\+?[0-9]+$');

/// [DialerPort] over the in-repo Kotlin channel.
class DeviceDialer implements DialerPort {
  const DeviceDialer({
    this.callPermission = const PermissionHandlerPhoneCall(),
  });

  final PhoneCallPermission callPermission;

  @override
  Future<bool> canPlaceCalls() async {
    try {
      return await _channel.invokeMethod<bool>('canPlaceCalls') ?? false;
    } on Object {
      return false;
    }
  }

  @override
  Future<String?> homeRegion() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('homeRegion');
      if (raw is! String || raw.length != 2) return null;
      return raw.toUpperCase();
    } on Object {
      return null;
    }
  }

  @override
  Future<void> dial(String number) async {
    // The last gate before an intent: digits and a leading plus only, so no
    // phone code (`*`, `#`) and no pause can reach the dialer.
    if (!_dialable.hasMatch(number)) throw const DialerUnavailable();
    final bool opened;
    try {
      opened =
          await _channel.invokeMethod<bool>('dial', {'number': number}) ??
          false;
    } on Object {
      throw const DialerUnavailable();
    }
    if (!opened) throw const DialerUnavailable();
  }

  @override
  Future<bool> canCallDirectly() async {
    try {
      return await callPermission.granted();
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> requestCallPermission() async {
    try {
      return await callPermission.request();
    } on Object {
      return false;
    }
  }

  @override
  Future<void> callDirect(String number) async {
    // The same last gate as [dial], and the one that keeps an emergency
    // number out of a direct call whatever the caller decided.
    if (!_dialable.hasMatch(number) || isEmergencyNumber(number)) {
      throw const DialerUnavailable();
    }
    final bool placed;
    try {
      placed =
          await _channel.invokeMethod<bool>('callDirect', {'number': number}) ??
          false;
    } on Object {
      throw const DialerUnavailable();
    }
    if (!placed) throw const DialerUnavailable();
  }
}
