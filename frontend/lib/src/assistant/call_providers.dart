import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/calls/contacts_port.dart';
import 'package:tempo/src/calls/device_calls.dart';
import 'package:tempo/src/calls/dialer_port.dart';

/// The phone's contacts: the permission and one narrow read. Tests override
/// it with a stand-in.
final contactsPortProvider = Provider<ContactsPort>(
  (ref) => const DeviceContacts(),
);

/// The phone's dialer: whether it can place calls, and opening it with a
/// number. The app never places the call itself.
final dialerPortProvider = Provider<DialerPort>((ref) => const DeviceDialer());

/// Whether the Contacts prompt has been shown and refused during this run of
/// the app. It is not asked again until the app restarts, as with the
/// microphone: the person's "no" is not a question to repeat on every call.
final contactsPromptRefusedProvider = StateProvider<bool>((ref) => false);
