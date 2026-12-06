/// The phone app could not be opened. Carries no number.
class DialerUnavailable implements Exception {
  const DialerUnavailable();

  @override
  String toString() => 'DialerUnavailable';
}

/// The Phone permission ("make and manage phone calls"), which only placing a
/// call directly needs. It is asked for when the person turns that on in
/// Settings, and at no other time.
abstract class PhoneCallPermission {
  /// Whether it is allowed now. Never shows a prompt.
  Future<bool> granted();

  /// Shows Android's prompt, or answers at once when it is already allowed or
  /// cannot be asked again. True when allowed.
  Future<bool> request();
}

/// Opening the phone's dialer with a number filled in. By default the app
/// never places the call itself: the person presses call in the dialer. Only
/// with the Settings switch "Place calls without opening the phone app" on,
/// and the Phone permission allowed, does [callDirect] place it.
abstract class DialerPort {
  /// Whether this phone has a phone app that can take a number.
  Future<bool> canPlaceCalls();

  /// The phone's home country as an upper case two letter code, or null when
  /// it cannot say.
  Future<String?> homeRegion();

  /// Opens the dialer with [number], which must be digits with an optional
  /// leading plus. Throws [DialerUnavailable] when it cannot.
  Future<void> dial(String number);

  /// Whether the Phone permission is allowed now, so [callDirect] can work.
  /// Never shows a prompt.
  Future<bool> canCallDirectly();

  /// Asks Android for the Phone permission. True when it is allowed. Called
  /// from Settings, when the person turns direct calls on, and nowhere else.
  Future<bool> requestCallPermission();

  /// Places a call to [number] at once, with no dialer. [number] must be
  /// digits with an optional leading plus and must not be an emergency
  /// number. Throws [DialerUnavailable] when it cannot, so the caller can fall
  /// back to [dial].
  Future<void> callDirect(String number);
}
