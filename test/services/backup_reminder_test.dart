import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trackit/models/expenses.dart';
import 'package:trackit/services/backup_reminder.dart';
import 'package:trackit/services/backup_service.dart';
import 'package:trackit/services/database_service.dart';

void main() {
  final now = DateTime(2026, 12, 10, 9);

  group('backupReminderDue', () {
    bool due({DateTime? last, DateTime? snoozed, int entries = 50}) =>
        backupReminderDue(
          lastBackup: last,
          snoozedUntil: snoozed,
          entries: entries,
          now: now,
        );

    test('never backed up: only once there is data worth keeping', () {
      expect(due(entries: 3), isFalse);
      expect(due(entries: BackupReminder.minEntries), isTrue);
    });

    test('due once the last backup is a month old', () {
      expect(due(last: now.subtract(const Duration(days: 29))), isFalse);
      expect(due(last: now.subtract(const Duration(days: 30))), isTrue);
    });

    test('"Later" hides it for a week', () {
      final old = now.subtract(const Duration(days: 60));
      expect(
        due(last: old, snoozed: now.add(const Duration(days: 1))),
        isFalse,
      );
      expect(
        due(last: old, snoozed: now.subtract(const Duration(hours: 1))),
        isTrue,
      );
    });
  });

  test('backupAge reads in days', () {
    expect(backupAge(DateTime(2026, 12, 10, 1), now: now), 'today');
    expect(backupAge(DateTime(2026, 12, 9, 23), now: now), 'yesterday');
    expect(backupAge(DateTime(2026, 11, 17), now: now), '23 days ago');
  });

  group('with a database', () {
    late Database db;
    setUp(() async => db = await DatabaseService.openInMemoryForTesting());

    Future<void> addExpenses(int n) async {
      for (var i = 0; i < n; i++) {
        await db.insert(
          'expenses',
          Expense(
            amount: 10,
            category: ExpenseCategory.food,
            timestamp: DateTime(2026, 11, 1),
          ).toMap(),
        );
      }
    }

    test('server mode never reminds; local mode does', () async {
      await addExpenses(BackupReminder.minEntries);
      final r = BackupReminder();
      expect(await r.isDue(serverMode: true, now: now), isFalse);
      expect(await r.isDue(serverMode: false, now: now), isTrue);

      await r.markBackedUp(now);
      expect(await r.isDue(serverMode: false, now: now), isFalse);
    });

    test('restoring an old backup keeps this phone\'s backup date', () async {
      await addExpenses(1);
      final r = BackupReminder();
      await r.markBackedUp(DateTime(2026, 1, 1));
      final file = await BackupService().exportJson();

      await r.markBackedUp(now);
      await BackupService().restore(file);
      expect(await r.lastBackup(), now);
    });
  });
}
