/// Numbers that are never dialed directly. The app places a call itself only
/// when the person turned that on in Settings, and an emergency call must
/// never be started by a bug or a wrong name match: those always open the
/// phone's dialer, where the person presses call.
///
/// No list of countries can be complete, so the rule is wider than a list: any
/// number of six digits or fewer is a service number (000, 112, 911, 999, 15,
/// 116 123, 13 11 14) and goes to the dialer. Real phone numbers are longer.
/// The native side adds the phone's own emergency list on top of this.
library;

/// The most digits a service number has.
const _longestServiceNumber = 6;

/// Whether [dial] (digits with an optional leading plus) is an emergency or
/// other short service number.
bool isEmergencyNumber(String dial) {
  final digits = dial.startsWith('+') ? dial.substring(1) : dial;
  return digits.length <= _longestServiceNumber;
}
