/// What the matcher needs to know about a person in the phone's contacts, and
/// nothing else: a name, a nickname, and numbers with their label and
/// whether Android marks one as the primary. There is no photo, email,
/// address or note on purpose, so no code that takes these can leak one.
///
/// These classes are never printed in full: their `toString` holds no name or
/// number, so a stray log line or an error message cannot write one down.
library;

/// One phone number of a contact.
class ContactPhone {
  const ContactPhone({
    required this.number,
    this.label = '',
    this.isPrimary = false,
  });

  /// The number as the contact has it, with whatever spaces and marks.
  final String number;

  /// The label as the contact app shows it: "Mobile", "Home", "Work",
  /// "Work Mobile", or a name the person gave it.
  final String label;

  /// Whether Android marks this as the contact's primary number.
  final bool isPrimary;

  @override
  String toString() => 'ContactPhone';
}

/// One person in the contacts.
class CallContact {
  const CallContact({
    required this.id,
    required this.displayName,
    this.nickname,
    required this.numbers,
  });

  /// Any string that tells two contacts apart. It is never shown.
  final String id;

  final String displayName;

  /// The contact's Nickname field, when it has one.
  final String? nickname;

  final List<ContactPhone> numbers;

  @override
  String toString() => 'CallContact';
}
