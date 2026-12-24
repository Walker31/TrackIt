import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import 'label_value_row.dart';

/// Shown where data failed to load, instead of an empty state that would
/// suggest there is nothing there, or a spinner that never stops.
class LoadError extends StatelessWidget {
  /// What failed, as it reads after "Couldn't load": "your budgets".
  final String what;
  final VoidCallback onRetry;

  /// Logged in debug builds, to find out why.
  final Object? error;

  const LoadError({
    super.key,
    required this.what,
    required this.onRetry,
    this.error,
  });

  @override
  Widget build(BuildContext context) {
    if (kDebugMode && error != null) debugPrint("Couldn't load $what: $error");
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: AppColors.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: FitOrStack(
              start: Text(
                "Couldn't load $what.",
                style: AppTextStyles.bodyMd.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              end: TextButton(onPressed: onRetry, child: const Text('Retry')),
            ),
          ),
        ],
      ),
    );
  }
}

/// A page whose content failed to load: keeps the app bar (so Back still
/// works) and centres a [LoadError].
class LoadErrorPage extends StatelessWidget {
  final String title;
  final String what;
  final VoidCallback onRetry;
  final Object? error;

  const LoadErrorPage({
    super.key,
    required this.title,
    required this.what,
    required this.onRetry,
    this.error,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: LoadError(what: what, onRetry: onRetry, error: error),
        ),
      ),
    ),
  );
}
