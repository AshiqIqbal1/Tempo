import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/api/api_exception.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/state_view.dart';

/// Picks what to show for a load: [data] once there is a value (kept while
/// refreshing), [error] after a failure, otherwise a spinner. A retry after
/// an error shows the spinner again rather than the stale error.
Widget asyncView<T>(
  AsyncValue<T> value, {
  required Widget Function(T data) data,
  required Widget Function(Object error) error,
}) {
  if (value.hasValue) return data(value.requireValue);
  if (value.hasError && !value.isLoading) return error(value.error!);
  return const LoadingView();
}

class LoadingView extends StatelessWidget {
  const LoadingView({super.key});

  @override
  Widget build(BuildContext context) =>
      const Center(child: CircularProgressIndicator());
}

/// A failed load with the reason and a Retry button.
class ErrorView extends StatelessWidget {
  const ErrorView({
    super.key,
    required this.title,
    required this.error,
    required this.onRetry,
  });

  final String title;
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final offline = error is NetworkException || error is ApiTimeoutException;
    return TempoStateView(
      icon: offline ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
      tint: context.colors.warn,
      title: title,
      body: describeError(error),
      actions: [
        PillButton(
          label: 'Retry',
          icon: Icons.refresh_rounded,
          onPressed: onRetry,
        ),
      ],
    );
  }
}

/// Shows [describeError] for [error] in a snack bar, if [context] is mounted.
void showErrorSnackBar(BuildContext context, Object error, {String? prefix}) {
  if (!context.mounted) return;
  final message = describeError(error);
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(prefix == null ? message : '$prefix: $message')),
  );
}
