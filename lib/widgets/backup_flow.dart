import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../services/app_mode_service.dart';
import '../services/backup_reminder.dart';
import '../services/backup_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import 'app_card.dart';
import 'app_snackbar.dart';

/// Asks where to save a backup of everything and saves it. Records the
/// time, so Settings and the Today reminder know how old the last one is.
/// True once a file was saved. [account] is the signed-in username, which
/// the backup records so a restore can tell whose data it holds.
Future<bool> saveBackupFile(BuildContext context, {String? account}) async {
  try {
    final json = await BackupService().exportJson(account: account);
    final date = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final name = 'trackit-backup-$date.json';
    final saved = await FilePicker.saveFile(
      fileName: name,
      bytes: utf8.encode(json),
      mimeType: 'application/json',
      dialogTitle: 'Save backup',
    );
    if (saved == null) return false;
    await BackupReminder().markBackedUp();
    if (context.mounted) AppSnackbar.success(context, 'Backup saved as $name.');
    return true;
  } catch (e) {
    if (context.mounted) {
      AppSnackbar.error(context, "Couldn't save the backup: $e");
    }
    return false;
  }
}

/// Today's nudge to save a backup, shown in local-only mode once the last
/// one is a month old (or there has never been one and there is data
/// worth keeping). "Later" hides it for a week.
class BackupReminderCard extends ConsumerStatefulWidget {
  const BackupReminderCard({super.key});

  @override
  ConsumerState<BackupReminderCard> createState() => _BackupReminderCardState();
}

class _BackupReminderCardState extends ConsumerState<BackupReminderCard> {
  late Future<({bool due, DateTime? last})> _state = _load();
  bool _busy = false;

  static Future<({bool due, DateTime? last})> _load() async {
    final reminder = BackupReminder();
    return (
      due: await reminder.isDue(serverMode: AppModeService.isServer),
      last: await reminder.lastBackup(),
    );
  }

  /// Also called from Undo toasts, which outlive the page: once it is
  /// closed there is nothing left to refresh.
  void _reload() {
    if (!mounted) return;
    setState(() {
      _state = _load();
    });
  }

  Future<void> _backUp() async {
    setState(() => _busy = true);
    await saveBackupFile(context);
    if (!mounted) return;
    _busy = false;
    _reload();
  }

  Future<void> _later() async {
    await BackupReminder().snooze();
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _state,
      builder: (context, snap) {
        final state = snap.data;
        if (state == null || !state.due) return const SizedBox.shrink();
        final last = state.last;
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child: AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.backup_outlined, color: AppColors.primary),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text('Back up your data', style: AppTextStyles.h3),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  last == null
                      ? 'Your data is only on this phone and has never been '
                            'backed up. Save a copy in case the phone is lost.'
                      : 'Your last backup was ${backupAge(last)}. Your data '
                            'is only on this phone.',
                  style: AppTextStyles.bodySm.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy ? null : _backUp,
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: const Text('Back up now'),
                    ),
                    TextButton(
                      onPressed: _busy ? null : _later,
                      child: const Text('Later'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
