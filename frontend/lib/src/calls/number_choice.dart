/// Which of a contact's numbers to call: the one asked for ("on work"), the
/// primary one, the only mobile, or a question.
///
///  1. A label said ("on work", "on mobile"): the number with that label. With
///     none, ask, and say the label is missing. With two, the primary of them
///     if exactly one is, else ask between them. When the number with that
///     label was refused (it has a phone code in it, or cannot be read), that
///     is the answer, not "no such label".
///  2. No label: the only number; else the primary if Android marks exactly
///     one; else the only mobile; else ask.
///
/// A number is only a candidate when it can be dialled (`phone_number.dart`),
/// and the same number saved twice counts once. It keeps every label it was
/// saved under, so "on work" finds the Work entry of a number that is also
/// saved as Mobile. A number labelled fax or pager is never a candidate: it is
/// not a number to call.
library;

import 'call_phrase.dart';
import 'contact.dart';
import 'fold.dart';
import 'phone_number.dart';

/// A number that can be called, as the contact has it and as it is dialled.
/// The same number saved under several labels is one option.
class NumberOption {
  const NumberOption(
    this.phone,
    this.dial, {
    this.isPrimary = false,
    this.labels = const [],
  });

  /// Every label this number is saved under, in the order the contact has
  /// them. [phone] is one of those entries.
  final List<String> labels;

  final ContactPhone phone;
  final DialableNumber dial;

  /// This number, or the same number saved again, is the primary.
  final bool isPrimary;

  @override
  String toString() => 'NumberOption';
}

/// The answer: [ChosenNumber], [AskWhichNumber] or [NoDialableNumber].
sealed class NumberChoice {
  const NumberChoice();
}

/// One number, clearly.
final class ChosenNumber extends NumberChoice {
  const ChosenNumber(this.phone, this.dial);

  final ContactPhone phone;
  final DialableNumber dial;

  @override
  String toString() => 'ChosenNumber';
}

/// More than one could be meant: ask which. [labelMissing] is set when a
/// label was asked for and the contact has no number with it, so [options]
/// are all the numbers there are.
final class AskWhichNumber extends NumberChoice {
  const AskWhichNumber(this.options, {this.labelMissing = false});

  final List<NumberOption> options;
  final bool labelMissing;

  @override
  String toString() => 'AskWhichNumber(${options.length})';
}

/// None of the contact's numbers can be dialled. [NumberProblem.codes] when
/// any has a phone code in it (the app says so), else
/// [NumberProblem.unreadable].
final class NoDialableNumber extends NumberChoice {
  const NoDialableNumber(this.problem);

  final NumberProblem problem;

  @override
  String toString() => 'NoDialableNumber($problem)';
}

/// The plain words for each label, as the contact app writes them.
const _plain = <NumberLabel, Set<String>>{
  NumberLabel.mobile: {
    'mobile',
    'cell',
    'cellphone',
    'cell phone',
    'mobile phone',
    'cellular',
  },
  NumberLabel.work: {'work', 'office', 'business'},
  NumberLabel.home: {'home', 'house', 'landline'},
};

/// Words that put a longer label under a label: "Work Mobile" is both.
const _contains = <NumberLabel, Set<String>>{
  NumberLabel.mobile: {'mobile', 'cell', 'cellphone', 'cellular'},
  NumberLabel.work: {'work', 'office', 'business'},
  NumberLabel.home: {'home', 'house', 'landline'},
};

/// One saved entry of a number that can be dialled, and which option it is.
class _Entry {
  const _Entry(this.phone, this.dial, this.option);

  final ContactPhone phone;
  final DialableNumber dial;

  /// The index of its option: entries of one number share it.
  final int option;
}

/// Whether [label] says the entry is not a number to call.
bool _notCallable(String label) {
  final f = foldText(label);
  return f.contains('fax') || f.contains('pager');
}

/// Whether the folded [label] is one of the plain words for [wanted].
bool _isPlain(String folded, NumberLabel wanted) =>
    _plain[wanted]!.contains(folded);

/// Whether the folded [label] has one of the words of [wanted] in it.
bool _hasWord(String folded, NumberLabel wanted) =>
    folded.split(' ').any(_contains[wanted]!.contains);

/// The entries with [wanted]: the ones that are called exactly that, or when
/// none is, the ones whose label has that word in it. One per number.
List<_Entry> _withLabel(List<_Entry> entries, NumberLabel wanted) {
  final folded = [for (final e in entries) foldText(e.phone.label)];
  var found = [
    for (var i = 0; i < entries.length; i++)
      if (_isPlain(folded[i], wanted)) entries[i],
  ];
  if (found.isEmpty) {
    found = [
      for (var i = 0; i < entries.length; i++)
        if (_hasWord(folded[i], wanted)) entries[i],
    ];
  }
  final seen = <int>{};
  return [
    for (final e in found)
      if (seen.add(e.option)) e,
  ];
}

NumberChoice _one(_Entry e) => ChosenNumber(e.phone, e.dial);

/// Chooses a number of [contact]. See the library comment.
NumberChoice chooseNumber(
  CallContact contact, {
  NumberLabel? label,
  String? homeCountryCode,
}) {
  final options = <NumberOption>[];
  final entries = <_Entry>[];
  final at = <String, int>{};
  final refused = <(String, NumberProblem)>[];
  var codes = false;
  for (final p in contact.numbers) {
    if (_notCallable(p.label)) continue;
    switch (checkNumber(p.number, homeCountryCode: homeCountryCode)) {
      case RefusedNumber(:final problem):
        if (problem == NumberProblem.codes) codes = true;
        refused.add((foldText(p.label), problem));
      case final DialableNumber d:
        var i = at[d.key];
        if (i == null) {
          i = options.length;
          at[d.key] = i;
          options.add(
            NumberOption(p, d, isPrimary: p.isPrimary, labels: [p.label]),
          );
        } else {
          final o = options[i];
          options[i] = NumberOption(
            o.phone,
            o.dial,
            isPrimary: o.isPrimary || p.isPrimary,
            labels: [...o.labels, p.label],
          );
        }
        entries.add(_Entry(p, d, i));
    }
  }
  if (options.isEmpty) {
    return NoDialableNumber(
      codes ? NumberProblem.codes : NumberProblem.unreadable,
    );
  }

  /// [e] as an option: its own entry and number, with what the whole number
  /// is saved as.
  NumberOption shown(_Entry e) {
    final o = options[e.option];
    return NumberOption(
      e.phone,
      e.dial,
      isPrimary: o.isPrimary,
      labels: o.labels,
    );
  }

  if (label != null) {
    final matches = _withLabel(entries, label);
    if (matches.isEmpty) {
      // The number with that label was not dialled, which is not the same as
      // the contact having none: say why.
      final gone = [
        for (final (f, problem) in refused)
          if (_isPlain(f, label) || _hasWord(f, label)) problem,
      ];
      if (gone.isNotEmpty) {
        return NoDialableNumber(
          gone.contains(NumberProblem.codes)
              ? NumberProblem.codes
              : NumberProblem.unreadable,
        );
      }
      return AskWhichNumber(options, labelMissing: true);
    }
    if (matches.length == 1) return _one(matches.first);
    final primary = [
      for (final e in matches)
        if (options[e.option].isPrimary) e,
    ];
    if (primary.length == 1) return _one(primary.first);
    return AskWhichNumber([for (final e in matches) shown(e)]);
  }

  if (options.length == 1) {
    return ChosenNumber(options.first.phone, options.first.dial);
  }
  final primary = options.where((o) => o.isPrimary).toList();
  if (primary.length == 1) {
    return ChosenNumber(primary.first.phone, primary.first.dial);
  }
  final mobiles = _withLabel(entries, NumberLabel.mobile);
  if (mobiles.length == 1) return _one(mobiles.first);
  return AskWhichNumber(options);
}
