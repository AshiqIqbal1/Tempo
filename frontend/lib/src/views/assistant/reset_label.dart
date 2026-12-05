import 'package:flutter/material.dart';

/// "Back at 5:00 PM", "Back tomorrow at 1:00 AM": when a used up limit ends,
/// in the phone's own time.
String resetLabel(BuildContext context, DateTime now, DateTime resetAt) {
  final back = resetAt.toLocal();
  final today = now.toLocal();
  final time = MaterialLocalizations.of(
    context,
  ).formatTimeOfDay(TimeOfDay.fromDateTime(back));
  final sameDay =
      back.year == today.year &&
      back.month == today.month &&
      back.day == today.day;
  if (sameDay) return 'Back at $time.';
  final tomorrow = DateTime(today.year, today.month, today.day + 1);
  final isTomorrow =
      back.year == tomorrow.year &&
      back.month == tomorrow.month &&
      back.day == tomorrow.day;
  if (isTomorrow) return 'Back tomorrow at $time.';
  return 'Back on ${MaterialLocalizations.of(context).formatShortDate(back)} '
      'at $time.';
}
