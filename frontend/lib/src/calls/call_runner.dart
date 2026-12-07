/// Arranging a call, step by step, from a sentence to the phone's dialer. It
/// reads the contacts once per command, matches the name in memory, asks the
/// person, and only then opens the dialer. Nothing here knows about the
/// server, the assistant or the screen: the chat controller gives it a
/// sentence read by `readCallPhrase`, shows what it answers, and passes the
/// person's answers back.
///
/// The steps of a call:
///
///  1. [start]: a digits-only or nameless request is answered at once. Else
///     the phone must have a phone app (before Contacts is touched), then the
///     Contacts permission is checked, every time. If it is not allowed, the
///     person is told why Tempo needs it ([CallExplain]) and [continueCall]
///     asks Android; a refusal is said once and not asked again in the same
///     run ([CallContactsOff]).
///  2. The contacts are read with a time limit and the name is matched. Nobody
///     is "I couldn't find ..."; one person is [CallConfirm]; several people
///     or several numbers are a [CallChoose], and [choose] picks one.
///  3. [confirm] pauses the music, then opens the dialer with the number. The
///     music stays paused. Nothing before this step pauses or dials. With the
///     Settings switch for direct calls on, the Phone permission allowed and a
///     number that is not an emergency number, it places the call instead; if
///     that cannot be done it opens the dialer and says so.
///
/// A question is answered once: the step that answers it clears it before it
/// does anything else, so a double tap hands off once. A new step, [cancel]
/// or [reset] drops any question and abandons any step still running, which
/// then ends with null and does nothing more, so a call never starts after
/// the chat was left.
///
/// A name or number never leaves this folder's objects. An error from a port
/// or the music is dropped, not passed on, so no message can hold either.
library;

import 'call_phrase.dart';
import 'call_prompt.dart';
import 'contact.dart';
import 'contact_match.dart';
import 'contacts_port.dart';
import 'dialer_port.dart';
import 'emergency_number.dart';
import 'number_choice.dart';
import 'phone_number.dart';
import 'region_code.dart';

/// A person and the one number to call, or the numbers still to choose from.
class _Pick {
  const _Pick.number(
    this.name,
    ContactPhone this.phone,
    DialableNumber this.dial,
  ) : options = null,
      askedLabel = null;

  const _Pick.ask(this.name, List<NumberOption> this.options, this.askedLabel)
    : phone = null,
      dial = null;

  final String name;
  final ContactPhone? phone;
  final DialableNumber? dial;

  /// The numbers to choose from, when [dial] is not decided yet.
  final List<NumberOption>? options;

  /// The label that was asked for and the contact does not have.
  final NumberLabel? askedLabel;
}

/// What the runner is waiting for.
sealed class _Pending {
  const _Pending(this.prompt);

  final CallPrompt prompt;
}

final class _WaitExplain extends _Pending {
  const _WaitExplain(super.prompt, this.request);

  final CallRequest request;
}

final class _WaitWho extends _Pending {
  const _WaitWho(super.prompt);
}

final class _WaitOff extends _Pending {
  const _WaitOff(super.prompt);
}

final class _WaitConfirm extends _Pending {
  const _WaitConfirm(super.prompt, this.name, this.dial);

  final String name;

  /// Digits and an optional plus: what the dialer gets.
  final String dial;
}

final class _WaitPhone extends _Pending {
  const _WaitPhone(super.prompt, this.name, this.dial);

  final String name;

  /// Digits and an optional plus: what the call goes to.
  final String dial;
}

final class _WaitChoose extends _Pending {
  const _WaitChoose(super.prompt, this.picks, this.heard);

  final List<_Pick> picks;

  /// What was said, for the question that follows a choice that is spoken.
  final String heard;
}

bool _never() => false;

void _nothing() {}

class CallRunner {
  CallRunner({
    required this.contacts,
    required this.dialer,
    required this.pauseMusic,
    required this.resumeMusic,
    required this.promptRefused,
    required this.markRefused,
    this.placeDirectly = _never,
    this.phoneAsked = _never,
    this.markPhoneAsked = _nothing,
    this.readTimeout = const Duration(seconds: 5),
  });

  final ContactsPort contacts;
  final DialerPort dialer;

  /// Pauses the music if it is playing. True when it paused some.
  final Future<bool> Function() pauseMusic;

  /// Starts the music again after the dialer could not be opened.
  final Future<void> Function() resumeMusic;

  /// Whether the person was asked for Contacts and said no during this run of
  /// the app. They are not asked again until it restarts.
  final bool Function() promptRefused;
  final void Function() markRefused;

  /// Whether the Settings switch "Place calls without opening the phone app"
  /// is on. Read when the call is handed off, so a change takes effect at
  /// once.
  final bool Function() placeDirectly;

  /// Whether the Phone permission was explained and asked for before, on this
  /// phone. It is explained and asked once: this is read, and [markPhoneAsked]
  /// called, when the explanation would be shown.
  final bool Function() phoneAsked;
  final void Function() markPhoneAsked;

  /// How long reading the contacts may take, and each quick question to the
  /// phone (can it call, is Contacts allowed, where is home). The permission
  /// prompt and the Settings page wait for the person and have no limit.
  final Duration readTimeout;

  int _epoch = 0;
  int _nextId = 1;
  _Pending? _pending;

  /// The question that waits for the person, or null.
  CallPrompt? get prompt => _pending?.prompt;

  /// Starts an operation: drops any question and abandons any step that is
  /// still running. Returns the mark that tells this step it is still wanted.
  int _begin() {
    _pending = null;
    return ++_epoch;
  }

  /// Drops any question and abandons any step still running, without a word.
  void reset() {
    _pending = null;
    _epoch++;
  }

  // ---- the steps ----

  /// Starts a call for [request]. Returns null when the step was abandoned.
  /// [messageId] is the message the answer is shown under.
  ///
  /// With the Settings switch on, a sure match is called at once, with no
  /// question. [beforeLaunch] is for voice mode: it runs after the music is
  /// paused and before the call is placed (see [confirm]).
  Future<CallOutcome?> start(
    CallRequest request, {
    required int messageId,
    Future<void> Function()? beforeLaunch,
  }) async {
    final epoch = _begin();
    return _begun(request, messageId, epoch, beforeLaunch);
  }

  /// What follows a request, once it has begun a step.
  Future<CallOutcome?> _begun(
    CallRequest request,
    int messageId,
    int epoch,
    Future<void> Function()? beforeLaunch,
  ) async {
    if (request.dialsDigits) {
      return const CallOutcome(CallEnd.stopped, digitsLine);
    }
    if (!request.hasName) {
      // The next thing said is the name.
      final prompt = CallWho(
        id: _nextId++,
        messageId: messageId,
        line: noNameLine,
      );
      _pending = _WaitWho(prompt);
      return CallOutcome(CallEnd.asks, prompt.line, prompt: prompt);
    }
    // Before Contacts is touched: a phone that cannot call needs neither.
    final can = await _canPlaceCalls();
    if (epoch != _epoch) return null;
    if (!can) return const CallOutcome(CallEnd.stopped, noDialerLine);

    final status = await _status();
    if (epoch != _epoch) return null;
    if (status == null) {
      return const CallOutcome(CallEnd.stopped, contactsUnreadableLine);
    }
    if (status != ContactsStatus.granted) {
      return _needsPermission(status, request, messageId);
    }
    return _lookup(request, messageId, epoch, beforeLaunch);
  }

  /// The person gave a name after "Who should I call?": [request] is what was
  /// said, read like any call. Returns null when [id] is not that question.
  Future<CallOutcome?> continueWho(
    int id,
    CallRequest request, {
    required int messageId,
    Future<void> Function()? beforeLaunch,
  }) async {
    final p = _pending;
    if (p is! _WaitWho || p.prompt.id != id) return null;
    final epoch = _begin();
    return _begun(request, messageId, epoch, beforeLaunch);
  }

  /// The person said Continue after the explanation: asks Android for the
  /// Contacts permission, and carries on with the same call.
  Future<CallOutcome?> continueCall(
    int id, {
    required int messageId,
    Future<void> Function()? beforeLaunch,
  }) async {
    final p = _pending;
    if (p is! _WaitExplain || p.prompt.id != id) return null;
    final epoch = _begin();
    ContactsStatus status;
    try {
      status = await contacts.request();
    } on Object {
      if (epoch != _epoch) return null;
      return const CallOutcome(CallEnd.stopped, contactsUnreadableLine);
    }
    if (epoch != _epoch) return null;
    if (status != ContactsStatus.granted) {
      markRefused();
      return _off(messageId);
    }
    return _lookup(p.request, messageId, epoch, beforeLaunch);
  }

  /// The person said Continue after the Phone permission was explained: asks
  /// Android, and places the call, or opens the phone app when it is refused.
  /// Returns null when [id] is not that question.
  Future<CallOutcome?> continuePhone(
    int id, {
    Future<void> Function()? beforeLaunch,
  }) async {
    final p = _pending;
    if (p is! _WaitPhone || p.prompt.id != id) return null;
    final epoch = _begin();
    try {
      await dialer.requestCallPermission();
    } on Object {
      // Refused or failed: the call goes to the phone app below.
    }
    if (epoch != _epoch) return null;
    return _handOff(
      p.name,
      p.dial,
      epoch,
      messageId: p.prompt.messageId,
      beforeLaunch: beforeLaunch,
      explained: true,
    );
  }

  /// The person chose card [index] of the question [id]. In chat a tap is the
  /// confirmation, so it hands off. With [thenConfirm] (a choice that was
  /// spoken) it asks "Call ...?" first. A person with several numbers and no
  /// label asked for goes on to ask which number. Returns null when [id] or
  /// [index] is not a question that is waiting.
  Future<CallOutcome?> choose(
    int id,
    int index, {
    bool thenConfirm = false,
    required int messageId,
    Future<void> Function()? beforeLaunch,
  }) async {
    final p = _pending;
    if (p is! _WaitChoose ||
        p.prompt.id != id ||
        index < 0 ||
        index >= p.picks.length) {
      return null;
    }
    final pick = p.picks[index];
    final epoch = _begin();
    final dial = pick.dial;
    final phone = pick.phone;
    if (dial == null || phone == null) {
      return _numbers(pick, p.heard, messageId);
    }
    // A person chosen in words is asked "Call ...?" first, unless the call
    // goes straight out anyway: the choice was the answer.
    if (thenConfirm && !_rings(dial)) {
      return _confirmPrompt(pick.name, phone, dial, messageId);
    }
    return _handOff(
      pick.name,
      dial.dial,
      epoch,
      messageId: messageId,
      beforeLaunch: beforeLaunch,
    );
  }

  /// The person said yes to "Call ...?". Pauses the music, opens the dialer
  /// and returns. Returns null when [id] is not the question that is waiting,
  /// so a second tap on the same button does nothing.
  ///
  /// [beforeLaunch] runs after the music is paused and before the dialer
  /// opens. Its failure or slowness never stops the call.
  Future<CallOutcome?> confirm(
    int id, {
    Future<void> Function()? beforeLaunch,
  }) async {
    final p = _pending;
    if (p is! _WaitConfirm || p.prompt.id != id) return null;
    final epoch = _begin();
    return _handOff(
      p.name,
      p.dial,
      epoch,
      messageId: p.prompt.messageId,
      beforeLaunch: beforeLaunch,
    );
  }

  /// The person said no, or tapped Cancel. Nothing is paused or dialed.
  /// Returns null when no question waits.
  ///
  /// With [unclear] the answer was not a clear yes or no, and the line says
  /// so.
  CallOutcome? cancel({bool unclear = false}) {
    final p = _pending;
    if (p == null) return null;
    _begin();
    if (unclear) return const CallOutcome(CallEnd.stopped, notClearLine);
    final line = switch (p) {
      _WaitConfirm(:final name) => cancelLine(name),
      _WaitExplain() => cancelExplainLine,
      _ => cancelPlainLine,
    };
    return CallOutcome(CallEnd.stopped, line);
  }

  /// Opens the phone's Settings page for the app, for the question [id]
  /// ("Contacts is off"), and closes the question. False when [id] is not
  /// that question.
  Future<bool> openSettings(int id) async {
    final p = _pending;
    if (p is! _WaitOff || p.prompt.id != id) return false;
    _begin();
    try {
      await contacts.openSettings();
    } on Object {
      // The person can open Settings themselves.
    }
    return true;
  }

  // ---- the permission ----

  CallOutcome _needsPermission(
    ContactsStatus status,
    CallRequest request,
    int messageId,
  ) {
    // Permanently denied cannot be asked, and a refusal in this run is not
    // asked again.
    if (status == ContactsStatus.permanentlyDenied || promptRefused()) {
      return _off(messageId);
    }
    final prompt = CallExplain(
      id: _nextId++,
      messageId: messageId,
      line: callExplainLine,
    );
    _pending = _WaitExplain(prompt, request);
    return CallOutcome(CallEnd.asks, prompt.line, prompt: prompt);
  }

  CallOutcome _off(int messageId) {
    final prompt = CallContactsOff(
      id: _nextId++,
      messageId: messageId,
      line: contactsOffLine,
    );
    _pending = _WaitOff(prompt);
    return CallOutcome(CallEnd.asks, prompt.line, prompt: prompt);
  }

  // ---- the lookup ----

  Future<CallOutcome?> _lookup(
    CallRequest request,
    int messageId,
    int epoch,
    Future<void> Function()? beforeLaunch,
  ) async {
    final List<ContactEntry> entries;
    try {
      entries = await contacts.read().timeout(readTimeout);
    } on Object {
      // The permission may have been taken back while it was read.
      final status = await _status();
      if (epoch != _epoch) return null;
      if (status != null && status != ContactsStatus.granted) {
        return _needsPermission(status, request, messageId);
      }
      return const CallOutcome(CallEnd.stopped, contactsUnreadableLine);
    }
    if (epoch != _epoch) return null;
    final region = await _homeRegion();
    if (epoch != _epoch) return null;
    final home = callingCodeForRegion(region);

    final people = [
      for (var i = 0; i < entries.length; i++)
        CallContact(
          id: '$i',
          displayName: entries[i].displayName,
          nickname: entries[i].nickname,
          numbers: [
            for (final n in entries[i].numbers)
              ContactPhone(
                number: n.number,
                label: n.label ?? '',
                isPrimary: n.isPrimary,
              ),
          ],
        ),
    ];

    // "call mum mobile" is a contact called that first, then "mum" on her
    // mobile. Keep the reading that found someone: it has the label.
    var used = request;
    var match = matchContacts(request, people, homeCountryCode: home);
    final other = request.alternative;
    if (match is NoContact && other != null) {
      used = other;
      match = matchContacts(other, people, homeCountryCode: home);
    }

    switch (match) {
      case NoContact():
        return CallOutcome(CallEnd.stopped, noMatchLine(request.name));
      case SureContact(:final candidate):
        return _one(
          candidate,
          used,
          home,
          messageId,
          epoch,
          beforeLaunch,
          guess: candidate.approximate,
        );
      case GuessContact(:final candidate):
        return _one(
          candidate,
          used,
          home,
          messageId,
          epoch,
          beforeLaunch,
          guess: true,
        );
      case SeveralContacts(:final candidates):
        return _several(candidates, used, home, messageId);
    }
  }

  /// One person: call at once when the match is sure and the switch for
  /// direct calls is on, else confirm the number, or ask which.
  Future<CallOutcome?> _one(
    CallCandidate candidate,
    CallRequest used,
    String? home,
    int messageId,
    int epoch,
    Future<void> Function()? beforeLaunch, {
    required bool guess,
  }) async {
    final (pick, problem) = _pickFor(candidate.contact, used, home);
    if (pick == null) {
      return _noNumber(candidate.contact.displayName, [?problem]);
    }
    final dial = pick.dial;
    if (!guess && dial != null && _rings(dial)) {
      return _handOff(
        pick.name,
        dial.dial,
        epoch,
        messageId: messageId,
        beforeLaunch: beforeLaunch,
      );
    }
    return _next(pick, used.name, messageId, guess: guess);
  }

  /// Whether a call to [dial] goes out with no question: the switch for
  /// direct calls is on and the number is in the phone's own country. A
  /// number in another country can cost more, so it is still asked.
  bool _rings(DialableNumber dial) => placeDirectly() && !dial.international;

  /// Several people: cards to choose from. Anyone with no number that can be
  /// dialed is left out; if one is left, it is not a sure match.
  CallOutcome _several(
    List<CallCandidate> candidates,
    CallRequest used,
    String? home,
    int messageId,
  ) {
    final picks = <_Pick>[];
    final problems = <NumberProblem>[];
    for (final c in candidates) {
      final (pick, problem) = _pickFor(c.contact, used, home);
      if (pick != null) picks.add(pick);
      if (problem != null) problems.add(problem);
    }
    if (picks.isEmpty) {
      return _noNumber(candidates.first.contact.displayName, problems);
    }
    if (picks.length == 1) {
      return _next(picks.single, used.name, messageId, guess: true);
    }
    final prompt = CallChoose(
      id: _nextId++,
      messageId: messageId,
      line: whichPersonLine(used.name),
      options: [
        for (var i = 0; i < picks.length; i++)
          CallOption(
            index: i,
            name: picks[i].name,
            label: _labelOf(picks[i].phone),
            maskedNumber: picks[i].dial == null
                ? null
                : maskNumber(picks[i].dial!.dial),
            international: picks[i].dial?.international ?? false,
          ),
      ],
    );
    _pending = _WaitChoose(prompt, picks, used.name);
    return CallOutcome(CallEnd.asks, prompt.line, prompt: prompt);
  }

  /// The number of [contact] to call, or the numbers to ask about, or why
  /// none can be dialed.
  (_Pick?, NumberProblem?) _pickFor(
    CallContact contact,
    CallRequest used,
    String? home,
  ) {
    final choice = chooseNumber(
      contact,
      label: used.label,
      homeCountryCode: home,
    );
    return switch (choice) {
      ChosenNumber(:final phone, :final dial) => (
        _Pick.number(contact.displayName, phone, dial),
        null,
      ),
      AskWhichNumber(:final options, :final labelMissing) => (
        _Pick.ask(
          contact.displayName,
          options,
          labelMissing ? used.label : null,
        ),
        null,
      ),
      NoDialableNumber(:final problem) => (null, problem),
    };
  }

  /// Nobody to call: the sentence says why when it was a phone code.
  CallOutcome _noNumber(String name, List<NumberProblem> problems) {
    return CallOutcome(
      CallEnd.stopped,
      problems.contains(NumberProblem.codes)
          ? dangerousNumberLine
          : noNumberLine(name),
    );
  }

  /// What follows a person who was picked: "Call ...?" when the number is
  /// known, else the question of which number.
  CallOutcome _next(
    _Pick pick,
    String heard,
    int messageId, {
    required bool guess,
  }) {
    final dial = pick.dial;
    final phone = pick.phone;
    if (dial == null || phone == null) return _numbers(pick, heard, messageId);
    return _confirmPrompt(
      pick.name,
      phone,
      dial,
      messageId,
      guess: guess,
      heard: heard,
    );
  }

  CallOutcome _confirmPrompt(
    String name,
    ContactPhone phone,
    DialableNumber dial,
    int messageId, {
    bool guess = false,
    String heard = '',
    String prefix = '',
  }) {
    final label = phone.label.trim().isEmpty ? null : phone.label.trim();
    final prompt = CallConfirm(
      id: _nextId++,
      messageId: messageId,
      line: confirmLine(
        name: name,
        label: label,
        international: dial.international,
        guess: guess,
        heard: heard,
        prefix: prefix,
      ),
      name: name,
      label: label,
      number: phone.number.trim(),
      international: dial.international,
      guess: guess,
      heard: heard,
    );
    _pending = _WaitConfirm(prompt, name, dial.dial);
    return CallOutcome(CallEnd.asks, prompt.line, prompt: prompt);
  }

  /// A person with several numbers: ask which. When the label asked for is
  /// missing the sentence says so; with only one number left there is
  /// nothing to ask, so it just asks to call it.
  CallOutcome _numbers(_Pick pick, String heard, int messageId) {
    final options = pick.options!;
    final asked = pick.askedLabel;
    final missing = asked == null
        ? ''
        : "I couldn't find a ${asked.name} number for ${pick.name}.";
    if (options.length == 1) {
      final only = options.single;
      return _confirmPrompt(
        pick.name,
        only.phone,
        only.dial,
        messageId,
        heard: heard,
        prefix: missing,
      );
    }
    final labels = [
      for (final o in options) o.phone.label.trim().toLowerCase(),
    ];
    final titles = [
      for (var i = 0; i < options.length; i++)
        labels[i].isNotEmpty && labels.where((l) => l == labels[i]).length == 1
            ? labels[i]
            : 'number ending ${numberEnd(options[i].dial.dial)}',
    ];
    final list = joinChoices(titles);
    final line = asked == null
        ? 'Which number for ${pick.name}: $list?'
        : '$missing Which one: $list?';
    final picks = [
      for (final o in options) _Pick.number(pick.name, o.phone, o.dial),
    ];
    final prompt = CallChoose(
      id: _nextId++,
      messageId: messageId,
      line: line,
      forNumbers: true,
      options: [
        for (var i = 0; i < options.length; i++)
          CallOption(
            index: i,
            name: pick.name,
            label: _labelOf(options[i].phone),
            maskedNumber: maskNumber(options[i].dial.dial),
            international: options[i].dial.international,
          ),
      ],
    );
    _pending = _WaitChoose(prompt, picks, heard);
    return CallOutcome(CallEnd.asks, prompt.line, prompt: prompt);
  }

  String? _labelOf(ContactPhone? phone) {
    final l = phone?.label.trim();
    return l == null || l.isEmpty ? null : l;
  }

  // ---- the hand-off ----

  /// The longest [confirm]'s `beforeLaunch` may take.
  static const _beforeLaunchWait = Duration(seconds: 2);

  Future<CallOutcome?> _handOff(
    String name,
    String dial,
    int epoch, {
    required int messageId,
    Future<void> Function()? beforeLaunch,
    bool explained = false,
  }) async {
    final wantDirect = placeDirectly() && !isEmergencyNumber(dial);
    if (wantDirect && !explained && !await _mayCallDirectly()) {
      if (epoch != _epoch) return null;
      if (!phoneAsked()) {
        // The first time: say why, before Android asks. Nothing is paused
        // and nothing is dialed while it waits.
        markPhoneAsked();
        final prompt = CallPhoneExplain(
          id: _nextId++,
          messageId: messageId,
          line: phoneExplainLine,
        );
        _pending = _WaitPhone(prompt, name, dial);
        return CallOutcome(CallEnd.asks, prompt.line, prompt: prompt);
      }
    }
    if (epoch != _epoch) return null;
    var paused = false;
    try {
      paused = await pauseMusic();
    } on Object {
      // The music is not a reason to stop the call.
    }
    if (epoch != _epoch) {
      if (paused) await _giveBack();
      return null;
    }
    if (beforeLaunch != null) {
      try {
        await beforeLaunch().timeout(_beforeLaunchWait);
      } on Object {
        // Whatever the caller had to let go of, the call goes on.
      }
      if (epoch != _epoch) {
        if (paused) await _giveBack();
        return null;
      }
    }
    // The person's own Call or yes has been given by now; this only chooses
    // between the dialer and placing the call. An emergency number never
    // goes directly.
    var how = CallHow.dialer;
    if (wantDirect) {
      if (await _placed(dial, epoch)) {
        return CallOutcome(
          CallEnd.opened,
          callingLine(name),
          name: name,
          how: CallHow.direct,
        );
      }
      if (epoch != _epoch) {
        if (paused) await _giveBack();
        return null;
      }
      how = CallHow.fellBack;
    }
    try {
      await dialer.dial(dial);
    } on Object {
      if (paused) await _giveBack();
      if (epoch != _epoch) return null;
      return const CallOutcome(CallEnd.stopped, dialerFailedLine);
    }
    return CallOutcome(
      CallEnd.opened,
      how == CallHow.fellBack ? fellBackLine(name) : openedLine(name),
      name: name,
      how: how,
    );
  }

  /// Whether the Phone permission is allowed now.
  Future<bool> _mayCallDirectly() async {
    try {
      return await dialer.canCallDirectly().timeout(readTimeout);
    } on Object {
      return false;
    }
  }

  /// Places the call directly. False when the permission is not allowed or
  /// the phone would not place it: the caller opens the dialer instead. Any
  /// error is dropped, so no message can hold a name or a number.
  Future<bool> _placed(String dial, int epoch) async {
    try {
      if (!await dialer.canCallDirectly().timeout(readTimeout)) return false;
      if (epoch != _epoch) return false;
      await dialer.callDirect(dial);
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> _giveBack() async {
    try {
      await resumeMusic();
    } on Object {
      // Nothing more to do.
    }
  }

  // ---- the phone, asked safely ----

  Future<bool> _canPlaceCalls() async {
    try {
      return await dialer.canPlaceCalls().timeout(readTimeout);
    } on Object {
      return false;
    }
  }

  Future<ContactsStatus?> _status() async {
    try {
      return await contacts.status().timeout(readTimeout);
    } on Object {
      return null;
    }
  }

  Future<String?> _homeRegion() async {
    try {
      return await dialer.homeRegion().timeout(readTimeout);
    } on Object {
      return null;
    }
  }
}
