/// Matching a name that was said or typed against the contacts on the phone,
/// all in memory and in one pass. Nothing here reads a contact from the
/// phone or writes one anywhere: the caller reads the contacts once per
/// command, with only the fields of [CallContact], and hands them in.
///
/// The bar is the song matcher's (`docs/voice.md`, "How sure it is"): a match
/// is sure at [confidentScore] and at least [confidentMargin] ahead of the
/// next one, a guess from [minScore], and nothing under that. Two people who
/// score alike are both offered. A sure match that is not [CallCandidate.approximate] may be
/// called at once, when the person has direct calls on; anything else is
/// asked first. The band and [CallCandidate.approximate] say how to word the
/// question ("I think you mean ...").
library;

import 'call_phrase.dart';
import 'contact.dart';
import 'fold.dart';
import 'name_score.dart';
import 'phone_number.dart';

export 'name_score.dart' show MatchKind;

/// A match is sure from this score, when it is also [confidentMargin] ahead.
const confidentScore = 85;

/// How far ahead of the next person the best must be to be sure.
const confidentMargin = 10;

/// The lowest score that is worth showing as a guess.
const minScore = 65;

/// The most people offered at once.
const maxChoices = 4;

/// One contact that could be the one meant.
class CallCandidate {
  const CallCandidate(this.contact, this.score, this.kind);

  final CallContact contact;

  /// 0 to 100.
  final int score;

  final MatchKind kind;

  /// The name was close, not the same: a typo or a sound-alike. Say what was
  /// heard.
  bool get approximate => kind == MatchKind.close;

  @override
  String toString() => 'CallCandidate($score, $kind)';
}

/// The answer: nobody, one person for sure, one guess, or several to choose
/// from.
sealed class ContactMatch {
  const ContactMatch();
}

/// Nobody in the contacts goes by that name.
final class NoContact extends ContactMatch {
  const NoContact();

  @override
  String toString() => 'NoContact';
}

/// One person, clearly: [candidate].
final class SureContact extends ContactMatch {
  const SureContact(this.candidate);

  final CallCandidate candidate;

  @override
  String toString() => 'SureContact($candidate)';
}

/// One person, but not clearly: say "I think you mean".
final class GuessContact extends ContactMatch {
  const GuessContact(this.candidate);

  final CallCandidate candidate;

  @override
  String toString() => 'GuessContact($candidate)';
}

/// More than one person could be meant. [candidates] is the best first, at
/// most [maxChoices] of them, and [total] how many there are.
final class SeveralContacts extends ContactMatch {
  const SeveralContacts(this.candidates, this.total);

  final List<CallCandidate> candidates;
  final int total;

  @override
  String toString() => 'SeveralContacts(${candidates.length} of $total)';
}

/// The best first: the higher score, then the surer kind, then the contact
/// with more numbers, then by name and id, so that the answer does not depend
/// on the order the phone listed the contacts in.
int _rank(CallCandidate a, CallCandidate b) {
  var c = b.score.compareTo(a.score);
  if (c != 0) return c;
  c = a.kind.index.compareTo(b.kind.index);
  if (c != 0) return c;
  c = b.contact.numbers.length.compareTo(a.contact.numbers.length);
  if (c != 0) return c;
  c = foldText(
    a.contact.displayName,
  ).compareTo(foldText(b.contact.displayName));
  if (c != 0) return c;
  return a.contact.id.compareTo(b.contact.id);
}

/// Whether [c] is as good a match as the best, [top], to be offered with it.
/// A name that is the same as what was said is not tied with one that only
/// contains it ("Mum" is not tied with "Mum Work"), nor with one that is only
/// another word for it: "Ibu" saved as Ibu is the person, and Mama and Mum
/// are offered only when nobody is called Ibu. Several contacts with the very
/// same name are still offered together.
bool _rivals(CallCandidate top, CallCandidate c) =>
    c.score > top.score - confidentMargin &&
    !(top.kind == MatchKind.exact &&
        (c.kind == MatchKind.part || c.kind == MatchKind.alias));

/// Turns candidates into the answer: sorts them, drops what is under
/// [minScore], and bands the rest. It does not look at numbers: the caller
/// has already counted one number once.
ContactMatch classifyMatches(Iterable<CallCandidate> found) {
  final list = [
    for (final c in found)
      if (c.score >= minScore) c,
  ]..sort(_rank);
  if (list.isEmpty) return const NoContact();
  final top = list.first;
  final rivals = [
    for (final c in list.skip(1))
      if (_rivals(top, c)) c,
  ];
  if (rivals.isEmpty) {
    return top.score >= confidentScore ? SureContact(top) : GuessContact(top);
  }
  final all = [top, ...rivals];
  return SeveralContacts(all.take(maxChoices).toList(), all.length);
}

/// The score of [c] for what was said, [q], or null. A name is matched as it
/// is saved, without the note after it ("Dan Smith (plumber)"), without a
/// leading "my" or "the", and by its nickname. The forms that are not the name
/// as saved are never "exact": they are part of it.
Score? _contactScore(NameText q, CallContact c) {
  Score? best;
  void consider(Score? s, {bool partOnly = false}) {
    if (s == null) return;
    if (partOnly) {
      s = s.kind == MatchKind.exact ? const Score(99, MatchKind.part) : s;
    }
    if (better(s, best)) best = s;
  }

  final full = NameText(c.displayName);
  consider(scoreNames(q, full));
  var base = full;
  final core = coreName(c.displayName);
  if (core != null) {
    base = NameText(core);
    consider(scoreNames(q, base), partOnly: true);
  }
  final bare = base.withoutDeterminer();
  if (bare != null) consider(scoreNames(q, bare), partOnly: true);
  final nick = c.nickname;
  if (nick != null && nick.trim().isNotEmpty) {
    consider(scoreNames(q, NameText(nick)));
  }
  return best;
}

/// The keys of [c]'s numbers: two contacts with the same key are the same
/// number. A number that cannot be dialled has a key of its own, so that it is
/// never taken for another contact's good one.
Set<String> _numberKeys(CallContact c, String? home) => {
  for (final p in c.numbers)
    switch (checkNumber(p.number, homeCountryCode: home)) {
      DialableNumber(:final key) => 'n$key',
      RefusedNumber() => 'x${p.number.trim()}',
    },
};

/// Matches [request] against [contacts].
///
/// A contact with no number is not a candidate: it cannot be called. A
/// contact whose numbers all belong to someone ranked at least as high counts
/// once: linked and duplicate entries for one number are one person.
/// [homeCountryCode] (digits, "61") is only used to tell that "0400 000 000"
/// and "+61 400 000 000" are one number.
///
/// A request for digits finds nobody: v1 only calls contacts.
ContactMatch matchContacts(
  CallRequest request,
  Iterable<CallContact> contacts, {
  String? homeCountryCode,
}) {
  if (request.dialsDigits) return const NoContact();
  final q = NameText(request.name);
  if (q.words.isEmpty) return const NoContact();

  final found = <CallCandidate>[];
  for (final c in contacts) {
    if (c.numbers.isEmpty) continue;
    final s = _contactScore(q, c);
    if (s != null && s.value >= minScore) {
      found.add(CallCandidate(c, s.value, s.kind));
    }
  }
  found.sort(_rank);

  final seen = <String>{};
  final once = <CallCandidate>[];
  for (final cand in found) {
    final keys = _numberKeys(cand.contact, homeCountryCode);
    if (keys.every(seen.contains)) continue;
    seen.addAll(keys);
    once.add(cand);
  }
  return classifyMatches(once);
}

/// [matchContacts] for what [readCallPhrase] read: the request, and if it
/// finds nobody, its [CallRequest.alternative].
ContactMatch matchCall(
  CallRequest request,
  Iterable<CallContact> contacts, {
  String? homeCountryCode,
}) {
  final first = matchContacts(
    request,
    contacts,
    homeCountryCode: homeCountryCode,
  );
  final other = request.alternative;
  if (first is NoContact && other != null) {
    return matchContacts(other, contacts, homeCountryCode: homeCountryCode);
  }
  return first;
}
