/// What the assistant is waiting for while a call is being arranged, and the
/// plain sentences it says. These are the values the chat shows and voice
/// mode speaks; they hold a name and a number, so they live in memory only
/// and print without either.
///
/// A [CallPrompt] is a question to the person: who will be called, which of
/// several people or numbers, may Tempo look in the contacts, and Contacts is
/// off. Each has an [id] so that an answer to an old question cannot act on a
/// newer one, and a [messageId], the message in the thread it is shown under.
///
/// Every [line] is a sentence that is fine to say aloud. None holds a number
/// (spec P10): the number is shown on the card, never spoken.
library;

/// A question that waits for the person.
sealed class CallPrompt {
  const CallPrompt({
    required this.id,
    required this.messageId,
    required this.line,
  });

  /// Unique for each question in a run of the app.
  final int id;

  /// The message in the thread this question belongs under.
  final int messageId;

  /// The question as written and as spoken. Never a number.
  final String line;
}

/// "Call Mum, mobile?" The only question that ends in the dialer.
final class CallConfirm extends CallPrompt {
  const CallConfirm({
    required super.id,
    required super.messageId,
    required super.line,
    required this.name,
    this.label,
    required this.number,
    this.international = false,
    this.guess = false,
    this.heard = '',
  });

  /// The contact's name as the contacts app has it.
  final String name;

  /// The number's label as the contacts app shows it ("Mobile"), or null.
  final String? label;

  /// The number as the contact has it, for the card. It is what will be
  /// dialed, with the spaces and marks it was saved with.
  final String number;

  /// The call is to another country than the phone's home.
  final bool international;

  /// The name was not an exact match, so [line] says what was heard.
  final bool guess;

  /// The name as it was said or typed.
  final String heard;

  @override
  String toString() => 'CallConfirm';
}

/// One card of a [CallChoose]: a person, or one of a person's numbers.
final class CallOption {
  const CallOption({
    required this.index,
    required this.name,
    this.label,
    this.maskedNumber,
    this.international = false,
  });

  /// What to give back to choose this card.
  final int index;

  final String name;

  /// The number's label, or null for none or when it is not known yet.
  final String? label;

  /// The end of the number, like "•••• 0111", or null when the person has
  /// several numbers and has still to say which.
  final String? maskedNumber;

  final bool international;

  @override
  String toString() => 'CallOption';
}

/// "Which John do you mean?" or "Which number for Priya: work or home?"
final class CallChoose extends CallPrompt {
  const CallChoose({
    required super.id,
    required super.messageId,
    required super.line,
    required this.options,
    this.forNumbers = false,
  });

  /// At most four, best first.
  final List<CallOption> options;

  /// The cards are one person's numbers, not several people.
  final bool forNumbers;

  @override
  String toString() => 'CallChoose';
}

/// "To call someone I need to look in your contacts." Shown before Android's
/// own prompt; Continue asks for the permission.
final class CallExplain extends CallPrompt {
  const CallExplain({
    required super.id,
    required super.messageId,
    required super.line,
  });

  @override
  String toString() => 'CallExplain';
}

/// "To ring people straight away I need permission to make phone calls."
/// Shown once, before Android's own prompt, the first time a call would be
/// placed directly and the Phone permission is not allowed. Continue asks
/// Android; the call is then placed, or the phone app is opened if it is
/// refused.
final class CallPhoneExplain extends CallPrompt {
  const CallPhoneExplain({
    required super.id,
    required super.messageId,
    required super.line,
  });

  @override
  String toString() => 'CallPhoneExplain';
}

/// "Who should I call?" The next thing the person says or types is the name,
/// and is matched on the phone like the name of any call.
final class CallWho extends CallPrompt {
  const CallWho({
    required super.id,
    required super.messageId,
    required super.line,
  });

  @override
  String toString() => 'CallWho';
}

/// "Contacts is off." The offer to open the phone's Settings.
final class CallContactsOff extends CallPrompt {
  const CallContactsOff({
    required super.id,
    required super.messageId,
    required super.line,
  });

  @override
  String toString() => 'CallContactsOff';
}

/// How a step of a call ended.
enum CallEnd {
  /// A question waits for the person: see [CallOutcome.prompt].
  asks,

  /// The dialer was opened, or the call was placed: see [CallOutcome.how].
  opened,

  /// It ended with a sentence: no one to call, an error, or a cancel.
  stopped,
}

/// How a call that went ahead was handed to the phone.
enum CallHow {
  /// The dialer was opened with the number filled in. The person presses call.
  dialer,

  /// The call was placed at once, because the person turned on "Place calls
  /// without opening the phone app".
  direct,

  /// A direct call was wanted but could not be placed (the Phone permission
  /// was taken back, or the phone refused), so the dialer was opened and the
  /// note says so.
  fellBack,
}

/// What a step of a call came to: the sentence to show and say, and the
/// question that waits, if one does.
class CallOutcome {
  const CallOutcome(
    this.end,
    this.line, {
    this.prompt,
    this.name,
    this.how = CallHow.dialer,
  });

  final CallEnd end;

  /// What to show and say.
  final String line;

  /// The question that waits, for [CallEnd.asks].
  final CallPrompt? prompt;

  /// Who the dialer was opened for or the call was placed to, for
  /// [CallEnd.opened].
  final String? name;

  /// How the call was handed to the phone, for [CallEnd.opened].
  final CallHow how;

  /// The note under the thread for [CallEnd.opened]: "Calling Mum", "Opened
  /// the phone app for Mum", or why the dialer was opened instead.
  String get note => switch (how) {
    CallHow.dialer => openedLabel(name ?? ''),
    CallHow.direct => callingLabel(name ?? ''),
    CallHow.fellBack => fellBackLabel(name ?? ''),
  };

  @override
  String toString() => 'CallOutcome($end)';
}

// ---------------------------------------------------------------------------
// The sentences. They are the copy deck of the call plan, in one place.
// ---------------------------------------------------------------------------

const callExplainLine =
    'To call someone I need to look in your contacts. They stay on this phone.';
const phoneExplainLine =
    'To ring people straight away I need permission to make phone calls. '
    'Android will ask once.';
const contactsOffLine =
    'Contacts is off. Turn it on in Settings to call people.';
const contactsUnreadableLine = "I couldn't read your contacts.";
const noDialerLine = "This phone can't place calls.";
const dialerFailedLine = "I couldn't open the phone app.";
const dangerousNumberLine =
    "That number has characters the phone treats as codes, so I won't dial it.";
const noNameLine = 'Who should I call?';
const digitsLine = 'I can only call people in your contacts.';

/// A reply to a question about a call that was not a clear answer. It is
/// handled on the phone and its words are not sent anywhere.
const notClearLine =
    "I didn't catch that, so I've dropped the call. "
    'Say call and a name to try again.';
const somethingWrongLine = "I couldn't do that.";

String noMatchLine(String name) => "I couldn't find $name in your contacts.";

String noNumberLine(String name) =>
    "I can't find a number I can dial for $name.";

String whichPersonLine(String heard) => 'Which $heard do you mean?';

/// The note under the thread once the dialer is open, without the full stop.
String openedLabel(String name) => 'Opened the phone app for $name';

/// [openedLabel] as a sentence.
String openedLine(String name) => '${openedLabel(name)}.';

/// The note under the thread once the call was placed, without the full stop.
String callingLabel(String name) => 'Calling $name';

/// [callingLabel] as a sentence.
String callingLine(String name) => '${callingLabel(name)}.';

/// The note when a direct call could not be placed and the dialer was opened
/// instead, without the full stop.
String fellBackLabel(String name) =>
    "Couldn't place the call directly, opened the phone app for $name";

/// [fellBackLabel] as a sentence, in the first person.
String fellBackLine(String name) =>
    "I couldn't place the call directly, so I opened the phone app for $name.";

String cancelLine(String name) => "Okay, I won't call $name.";
const cancelExplainLine = "Okay, I won't look in your contacts.";
const cancelPlainLine = 'Okay.';

/// "Call Mum, mobile?", or for a guess "I heard "Mun". I think you mean Mum,
/// mobile. Call them?". [prefix] starts the sentence when there is
/// something to say first. The number is not in it.
String confirmLine({
  required String name,
  String? label,
  bool international = false,
  bool guess = false,
  String heard = '',
  String prefix = '',
}) {
  final who = StringBuffer(name);
  final l = label?.trim().toLowerCase();
  if (l != null && l.isNotEmpty) who.write(', $l');
  if (international) who.write(', international number');
  final body = guess
      ? 'I heard "$heard". I think you mean $who. Call them?'
      : 'Call $who?';
  return prefix.isEmpty ? body : '$prefix $body';
}

/// "a, b or c".
String joinChoices(List<String> items) {
  if (items.length < 2) return items.join();
  final head = items.sublist(0, items.length - 1).join(', ');
  return '$head or ${items.last}';
}

/// The end of a number for a card: "•••• 0111". [dial] is digits and an
/// optional plus.
String maskNumber(String dial) {
  final digits = dial.replaceAll(RegExp(r'[^0-9]'), '');
  final end = digits.length <= 4 ? digits : digits.substring(digits.length - 4);
  return '•••• $end';
}

/// The last four digits of [dial], for telling two numbers apart in words.
String numberEnd(String dial) => maskNumber(dial).substring('•••• '.length);
