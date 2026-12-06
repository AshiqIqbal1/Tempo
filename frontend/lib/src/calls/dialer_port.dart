/// The phone app could not be opened. Carries no number.
class DialerUnavailable implements Exception {
  const DialerUnavailable();

  @override
  String toString() => 'DialerUnavailable';
}

/// Opening the phone's dialer with a number filled in. The app never places
/// the call itself.
abstract class DialerPort {
  /// Whether this phone has a phone app that can take a number.
  Future<bool> canPlaceCalls();

  /// The phone's home country as an upper case two letter code, or null when
  /// it cannot say.
  Future<String?> homeRegion();

  /// Opens the dialer with [number], which must be digits with an optional
  /// leading plus. Throws [DialerUnavailable] when it cannot.
  Future<void> dial(String number);
}
