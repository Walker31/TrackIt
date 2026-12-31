import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trackit/models/expenses.dart';
import 'package:trackit/services/database_service.dart';
import 'package:trackit/services/nudge_service.dart';
import 'package:trackit/services/recurring_service.dart';
import 'package:trackit/services/reminder_plan.dart';
import 'package:trackit/services/reminder_service.dart';

/// Android may deliver these up to an hour late, so reminders planned close
/// together used to arrive at once.
void main() {
  late Database db;
  final morning = DateTime(2026, 11, 23, 8);
  setUp(() async => db = await DatabaseService.openInMemoryForTesting());

  Future<void> bill(String name, double amount, DateTime due) =>
      RecurringService().save(
        RecurringRule.starting(
          amount: amount,
          type: TxnType.expense,
          category: ExpenseCategory.other,
          description: name,
          frequency: Frequency.monthly,
          first: due,
        ),
      );

  void expectSpaced(List<PlannedReminder> plan) {
    final times = [for (final r in plan) r.at]..sort();
    for (var i = 1; i < times.length; i++) {
      expect(
        times[i].difference(times[i - 1]),
        greaterThanOrEqualTo(reminderGap),
        reason: '${times[i - 1]} and ${times[i]}',
      );
    }
    expect(plan.map((r) => r.id).toSet(), hasLength(plan.length));
  }

  test('nudges keep clear of the check-in, whatever the install', () async {
    for (var salt = 0; salt < 40; salt++) {
      await db.insert('settings', {
        'key': 'nudge_salt',
        'value': '${salt * 7919}',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      final plan = await ReminderService().plan(now: morning);
      expectSpaced(plan);
      expect(plan.where((r) => r.payload == 'add_expense'), isNotEmpty);
    }
  });

  test('bills due the same day share one reminder, which also stands in '
      'for that evening\'s check-in', () async {
    await bill('Rent', 15000, DateTime(2026, 11, 26));
    await bill('Netflix', 649, DateTime(2026, 11, 26));
    await bill('Gym', 1200, DateTime(2026, 11, 28));
    final plan = await ReminderService().plan(now: morning);
    expectSpaced(plan);

    final evening = plan.where((r) => r.at.day == 25 && r.at.hour >= 18);
    expect(evening.single.title, '2 bills due tomorrow');
    expect(evening.single.body, contains('Rent ₹15,000'));
    expect(evening.single.body, contains('Netflix ₹649'));
    expect(evening.single.body, contains('log today'));
    expect(
      plan.singleWhere((r) => r.at.day == 27 && r.at.hour >= 18).title,
      'Gym due tomorrow',
    );
  });

  test('bill reminders keep the minutes of the chosen time', () async {
    await RecurringService().setReminderTime(19, 30);
    await bill('Rent', 15000, DateTime(2026, 11, 26));
    final planned = await RecurringService().billReminders(
      now: DateTime(2026, 11, 23, 9),
    );
    expect(planned.single.at, DateTime(2026, 11, 25, 19, 30));
  });

  test('opening the app after a bill reminder does not bring the check-in '
      'back', () async {
    await bill('Rent', 15000, DateTime(2026, 11, 24));
    final plan = await ReminderService().plan(
      now: DateTime(2026, 11, 23, 19, 30),
    );
    expect(plan.where((r) => r.at.day == 23), isEmpty);
  });

  test('switching the check-in off frees the evening for nudges', () async {
    await ReminderService().setEnabled(false);
    await NudgeService().setWindow(19 * 60, 20 * 60 + 30);
    final plan = await ReminderService().plan(now: morning);
    expect(plan, isNotEmpty);
    expect(plan.every((r) => r.payload == 'add_expense'), isTrue);
  });
}
