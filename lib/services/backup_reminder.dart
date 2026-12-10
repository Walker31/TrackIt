import 'database_service.dart';
import 'prefs_service.dart';

/// When the last backup file was saved, and whether to remind about the
/// next one. Both keys belong to this install, so a restore leaves them
/// alone (see BackupService).
class BackupReminder {
  static const lastBackupKey = 'last_backup_at';
  static const snoozedUntilKey = 'backup_reminder_snoozed_until';

  /// How old a backup can get before Today suggests a new one.
  static const dueAfter = Duration(days: 30);

  /// How long "Later" hides the reminder.
  static const snoozeFor = Duration(days: 7);

  /// Entries (transactions and workouts) before a first backup is worth
  /// suggesting: a brand-new install has nothing to lose yet.
  static const minEntries = 20;

  final PrefsService _prefs = PrefsService();

  Future<DateTime?> lastBackup() async =>
      DateTime.tryParse(await _prefs.get(lastBackupKey) ?? '');

  Future<void> markBackedUp([DateTime? at]) =>
      _prefs.set(lastBackupKey, (at ?? DateTime.now()).toIso8601String());

  Future<void> snooze([DateTime? now]) => _prefs.set(
    snoozedUntilKey,
    (now ?? DateTime.now()).add(snoozeFor).toIso8601String(),
  );

  /// Whether Today should show the reminder. Server mode keeps a copy on
  /// the server, so it never does.
  Future<bool> isDue({required bool serverMode, DateTime? now}) async {
    if (serverMode) return false;
    final db = await DatabaseService().getDatabase();
    final counts = await db.rawQuery(
      'SELECT (SELECT COUNT(*) FROM expenses) + (SELECT COUNT(*) FROM workouts) '
      'AS n',
    );
    return backupReminderDue(
      lastBackup: await lastBackup(),
      snoozedUntil: DateTime.tryParse(await _prefs.get(snoozedUntilKey) ?? ''),
      entries: (counts.first['n'] as num?)?.toInt() ?? 0,
      now: now ?? DateTime.now(),
    );
  }
}

/// The reminder rule on its own: due when there is enough data to lose,
/// the last backup is missing or older than [BackupReminder.dueAfter],
/// and "Later" was not pressed in the past week.
bool backupReminderDue({
  required DateTime? lastBackup,
  required DateTime? snoozedUntil,
  required int entries,
  required DateTime now,
}) {
  if (snoozedUntil != null && now.isBefore(snoozedUntil)) return false;
  if (lastBackup == null) return entries >= BackupReminder.minEntries;
  return now.difference(lastBackup) >= BackupReminder.dueAfter;
}

/// "today", "yesterday", "23 days ago".
String backupAge(DateTime last, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final days = DateTime(
    n.year,
    n.month,
    n.day,
  ).difference(DateTime(last.year, last.month, last.day)).inDays;
  if (days <= 0) return 'today';
  if (days == 1) return 'yesterday';
  return '$days days ago';
}
