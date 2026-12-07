import 'package:flutter/material.dart';

/// Colors and text styles shared by the connect screen and the loading,
/// error and empty states, matching the app's existing dark look.
abstract final class TempoStyle {
  /// Dark grey, the same as the app's page colour.
  static const background = Color(0xFF121216);
  static const error = Colors.redAccent;

  static final muted = Colors.white.withValues(alpha: 0.5);
  static final faint = Colors.white.withValues(alpha: 0.35);
  static final fieldFill = Colors.white.withValues(alpha: 0.08);
  static const icon = Colors.white24;

  static const title = TextStyle(
    color: Colors.white,
    fontSize: 28,
    fontWeight: FontWeight.w800,
  );

  static final body = TextStyle(color: muted, fontSize: 14);
  static final stateTitle = TextStyle(color: muted, fontSize: 16);
  static final stateDetail = TextStyle(color: faint, fontSize: 13);
  static const errorText = TextStyle(color: error, fontSize: 13);

  static InputDecoration field(String hint, IconData icon) => InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: faint, fontSize: 16),
    prefixIcon: Icon(icon, color: Colors.white.withValues(alpha: 0.4)),
    filled: true,
    fillColor: fieldFill,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide.none,
    ),
    contentPadding: const EdgeInsets.symmetric(vertical: 14),
  );
}
