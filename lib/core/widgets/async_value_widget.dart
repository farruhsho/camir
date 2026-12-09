import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/platform_med_access.dart';
import '../utils/error_messages.dart';

/// Renders an [AsyncValue]: spinner while loading, a friendly error with retry,
/// or the data via [builder].
class AsyncValueWidget<T> extends StatelessWidget {
  const AsyncValueWidget({
    super.key,
    required this.value,
    required this.builder,
    this.onRetry,
  });

  final AsyncValue<T> value;
  final Widget Function(T data) builder;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return value.when(
      data: builder,
      loading: () => const Center(child: CircularProgressIndicator()),
      // Медданные чужой клиники закрыты для владельца платформы (5ж) — не
      // ошибка: тот же экран «закрыто», что у раздела, без «Повторить».
      error: (err, _) => err is PlatformMedClosed
          ? const PlatformMedClosedView(scaffold: false)
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.error_outline,
                      size: 40,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(height: 12),
                    Text(friendlyError(err), textAlign: TextAlign.center),
                    if (onRetry != null) ...[
                      const SizedBox(height: 12),
                      FilledButton.tonal(
                        onPressed: onRetry,
                        child: const Text('Повторить'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }
}
