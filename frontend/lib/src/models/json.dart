/// Lenient readers for server JSON: a missing, null or wrong-typed field
/// yields the fallback instead of throwing.
library;

String readString(Map<String, dynamic> json, String key, String fallback) {
  final value = json[key];
  return value is String && value.trim().isNotEmpty ? value : fallback;
}

int? readInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is int) return value;
  if (value is double && value.isFinite && value == value.roundToDouble()) {
    return value.toInt();
  }
  return null;
}

double readDouble(Map<String, dynamic> json, String key, double fallback) {
  final value = json[key];
  return value is num && value.isFinite ? value.toDouble() : fallback;
}
