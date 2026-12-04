import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/api/api_exception.dart';
import 'package:frontend/src/widgets/tempo_style.dart';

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
    return _StateLayout(
      icon: offline ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
      title: title,
      detail: describeError(error),
      action: FilledButton.tonal(
        onPressed: onRetry,
        child: const Text('Retry'),
      ),
    );
  }
}

/// A successful load with nothing to show.
class EmptyView extends StatelessWidget {
  const EmptyView({
    super.key,
    required this.icon,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final label = actionLabel;
    return _StateLayout(
      icon: icon,
      title: message,
      action: label == null
          ? null
          : FilledButton.tonal(onPressed: onAction, child: Text(label)),
    );
  }
}

class _StateLayout extends StatelessWidget {
  const _StateLayout({
    required this.icon,
    required this.title,
    this.detail,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final detail = this.detail;
    final action = this.action;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: TempoStyle.icon, size: 56),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TempoStyle.stateTitle,
            ),
            if (detail != null) ...[
              const SizedBox(height: 6),
              Text(
                detail,
                textAlign: TextAlign.center,
                style: TempoStyle.stateDetail,
              ),
            ],
            if (action != null) ...[const SizedBox(height: 16), action],
          ],
        ),
      ),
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
