import 'package:flutter/material.dart';

import '../domain/source_connection.dart';
import '../services/telegram_account.dart';

String sourceText(BuildContext context, String english, String ukrainian) =>
    Localizations.localeOf(context).languageCode == 'uk' ? ukrainian : english;

String sourceStatus(BuildContext context, SourceConnection state) =>
    switch (state) {
      SourceConnection.disconnected => sourceText(
        context,
        'Not connected',
        'Не підключено',
      ),
      SourceConnection.connecting => sourceText(
        context,
        'Connecting…',
        'Підключення…',
      ),
      SourceConnection.authorizationRequired => sourceText(
        context,
        'Sign-in required',
        'Потрібен вхід',
      ),
      SourceConnection.connected => sourceText(
        context,
        'Connected',
        'Підключено',
      ),
      SourceConnection.synchronizing => sourceText(
        context,
        'Synchronizing…',
        'Синхронізація…',
      ),
      SourceConnection.expired => sourceText(
        context,
        'Session expired',
        'Термін дії сесії минув',
      ),
      SourceConnection.unavailable => sourceText(
        context,
        'Temporarily unavailable',
        'Тимчасово недоступно',
      ),
      SourceConnection.error => sourceText(
        context,
        'Connection error',
        'Помилка підключення',
      ),
    };

SourceConnection telegramStatus(
  TelegramAccount account, {
  required bool syncing,
}) {
  if (account.disconnecting || account.state == TelegramAuth.connecting) {
    return SourceConnection.connecting;
  }
  if (account.authorized) {
    if (syncing) return SourceConnection.synchronizing;
    return SourceConnection.connected;
  }
  if (account.signedOut || !account.configured) {
    return SourceConnection.disconnected;
  }
  if (account.state == TelegramAuth.offline) {
    return SourceConnection.unavailable;
  }
  return SourceConnection.authorizationRequired;
}

String sourceDate(BuildContext context, DateTime? date) {
  if (date == null) {
    return sourceText(
      context,
      'No successful sync yet',
      'Ще не синхронізовано',
    );
  }
  final local = date.toLocal();
  final formatter = MaterialLocalizations.of(context);
  return '${formatter.formatShortDate(local)} · ${formatter.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
}

String sourceDeadline(BuildContext context, String value) {
  final date = DateTime.tryParse(value);
  return date == null ? value : MaterialLocalizations.of(context).formatMediumDate(date);
}

Future<T?> openSourcePage<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(MaterialPageRoute(builder: (_) => page));

Future<bool> confirmSourceAction(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

class SourceHeading extends StatelessWidget {
  const SourceHeading({
    super.key,
    required this.title,
    required this.icon,
    required this.status,
    this.detail,
    this.avatar,
  });
  final String title;
  final IconData icon;
  final SourceConnection status;
  final String? detail;
  final ImageProvider<Object>? avatar;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final caution = const {
      SourceConnection.error,
      SourceConnection.expired,
      SourceConnection.unavailable,
    }.contains(status);
    return Row(
      children: [
        CircleAvatar(
          backgroundColor: colors.primaryContainer,
          foregroundColor: colors.onPrimaryContainer,
          foregroundImage: avatar,
          onForegroundImageError: avatar == null ? null : (_, _) {},
          child: Icon(icon),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: theme.textTheme.titleMedium),
              if (detail != null)
                Text(detail!, style: theme.textTheme.bodySmall),
              Text(
                sourceStatus(context, status),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: caution ? colors.error : colors.primary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class SourceLink extends StatelessWidget {
  const SourceLink({
    super.key,
    required this.icon,
    required this.title,
    this.detail,
    this.onTap,
  });
  final IconData icon;
  final String title;
  final String? detail;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: detail == null ? null : Text(detail!),
    trailing: const Icon(Icons.chevron_right),
    onTap: onTap,
    enabled: onTap != null,
  );
}
