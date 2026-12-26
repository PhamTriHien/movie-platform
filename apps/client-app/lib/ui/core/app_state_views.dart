import 'package:flutter/material.dart';

import 'app_theme.dart';

class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
    this.compact = false,
  });

  final IconData icon;
  final String title;
  final String? description;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).colorScheme.primary;
    return _AppStatusView(
      icon: icon,
      iconColor: primaryColor,
      badgeColor: primaryColor.withValues(alpha: 0.16),
      badgeBorderColor: primaryColor.withValues(alpha: 0.28),
      title: title,
      description: description,
      actionLabel: actionLabel,
      actionIcon: actionIcon,
      onAction: onAction,
      compact: compact,
    );
  }
}

class AppErrorState extends StatelessWidget {
  const AppErrorState({
    super.key,
    required this.title,
    this.description,
    this.icon = Icons.error_outline_rounded,
    this.actionLabel = 'Thử lại',
    this.actionIcon = Icons.refresh_rounded,
    this.onRetry,
    this.compact = false,
  });

  final String title;
  final String? description;
  final IconData icon;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onRetry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final errorColor = Theme.of(context).colorScheme.error;
    return _AppStatusView(
      icon: icon,
      iconColor: errorColor,
      badgeColor: errorColor.withValues(alpha: 0.14),
      badgeBorderColor: errorColor.withValues(alpha: 0.3),
      title: title,
      description: description,
      actionLabel: actionLabel,
      actionIcon: actionIcon,
      onAction: onRetry,
      compact: compact,
    );
  }
}

class _AppStatusView extends StatelessWidget {
  const _AppStatusView({
    required this.icon,
    required this.iconColor,
    required this.badgeColor,
    required this.badgeBorderColor,
    required this.title,
    this.description,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
    this.compact = false,
  });

  final IconData icon;
  final Color iconColor;
  final Color badgeColor;
  final Color badgeBorderColor;
  final String title;
  final String? description;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final badgeSize = compact ? 52.0 : 68.0;
    final iconSize = compact ? 24.0 : 32.0;
    final hasDescription = description != null && description!.trim().isNotEmpty;
    final hasAction =
        onAction != null && actionLabel != null && actionLabel!.trim().isNotEmpty;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 16 : 24,
            vertical: compact ? 20 : 32,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: badgeColor,
                  shape: BoxShape.circle,
                  border: Border.all(color: badgeBorderColor),
                ),
                child: SizedBox(
                  width: badgeSize,
                  height: badgeSize,
                  child: Icon(icon, size: iconSize, color: iconColor),
                ),
              ),
              SizedBox(height: compact ? 12 : 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: (compact ? textTheme.titleMedium : textTheme.titleLarge)
                    ?.copyWith(color: AppTheme.textPrimary),
              ),
              if (hasDescription) ...[
                const SizedBox(height: 8),
                Text(
                  description!.trim(),
                  textAlign: TextAlign.center,
                  style: textTheme.bodyMedium?.copyWith(
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
              if (hasAction) ...[
                SizedBox(height: compact ? 16 : 20),
                if (actionIcon != null)
                  FilledButton.icon(
                    onPressed: onAction,
                    icon: Icon(actionIcon, size: 18),
                    label: Text(actionLabel!),
                  )
                else
                  FilledButton(
                    onPressed: onAction,
                    child: Text(actionLabel!),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
