import 'package:flutter/material.dart';

/// "at 5:00 PM", "tomorrow at 1:00 AM", "on 3 Jan at 9:00 AM": when a used up
/// limit ends, in the phone's own time. The two public wordings below put it
/// in a sentence.
String _resetWhen(BuildContext context, DateTime now, DateTime resetAt) {
  final back = resetAt.toLocal();
  final today = now.toLocal();
  final time = MaterialLocalizations.of(
    context,
  ).formatTimeOfDay(TimeOfDay.fromDateTime(back));
  final sameDay =
      back.year == today.year &&
      back.month == today.month &&
      back.day == today.day;
  if (sameDay) return 'at $time';
  final tomorrow = DateTime(today.year, today.month, today.day + 1);
  final isTomorrow =
      back.year == tomorrow.year &&
      back.month == tomorrow.month &&
      back.day == tomorrow.day;
  if (isTomorrow) return 'tomorrow at $time';
  return 'on ${MaterialLocalizations.of(context).formatShortDate(back)} '
      'at $time';
}

/// "Back at 5:00 PM", "Back tomorrow at 1:00 AM": when a used up limit ends,
/// in the phone's own time.
String resetLabel(BuildContext context, DateTime now, DateTime resetAt) =>
    'Back ${_resetWhen(context, now, resetAt)}.';

/// The same moment said by the assistant: "I'm back at 5:00 PM."
String resetSentence(BuildContext context, DateTime now, DateTime resetAt) =>
    "I'm back ${_resetWhen(context, now, resetAt)}.";
