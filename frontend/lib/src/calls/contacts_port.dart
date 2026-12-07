/// One phone number of a contact, with only what the call feature needs.
class ContactNumber {
  const ContactNumber({
    required this.number,
    this.label,
    this.isPrimary = false,
  });

  /// As saved in the phone book. Not cleaned: the number cleaner decides
  /// whether it may be dialed.
  final String number;

  /// A plain label such as mobile, home or work. Null when none.
  final String? label;

  /// Android marks this as the contact's main number.
  final bool isPrimary;
}

/// One person from the phone's contacts. The data type has no photo, email,
/// address or note on purpose: nothing else is read.
class ContactEntry {
  const ContactEntry({
    required this.displayName,
    required this.numbers,
    this.nickname,
  });

  final String displayName;
  final String? nickname;
  final List<ContactNumber> numbers;
}

enum ContactsStatus { granted, denied, permanentlyDenied }

/// Reading the contacts failed. Carries no name or number.
class ContactsUnreadable implements Exception {
  const ContactsUnreadable();

  @override
  String toString() => 'ContactsUnreadable';
}

/// The Contacts permission, in the style of `MicPermission`.
abstract class ContactsPermission {
  /// The permission as it is now, without asking.
  Future<ContactsStatus> status();

  /// Shows the system prompt. Does nothing when the person chose "don't ask
  /// again".
  Future<ContactsStatus> request();

  /// Opens the app's page in the phone's settings.
  Future<void> openSettings();
}

/// The phone's contacts: the permission and one narrow read.
abstract class ContactsPort implements ContactsPermission {
  /// Reads the contacts once, with a narrow projection, at the moment of a
  /// command. Throws [ContactsUnreadable] when it fails. Callers check
  /// [status] first.
  Future<List<ContactEntry>> read();
}
