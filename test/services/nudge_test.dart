import 'package:flutter_test/flutter_test.dart';
import 'package:trackit/models/expenses.dart';
import 'package:trackit/services/database_service.dart';
import 'package:trackit/services/nudge_lines.dart';
import 'package:trackit/services/nudge_service.dart';
import 'package:trackit/services/prefs_service.dart';

void main() {
  final morning = DateTime(2026, 11, 23, 8); // a Monday, before the window

  group('lines', () {
    test('at least 100, all different, short enough for a notification', () {
      expect(nudgeLines.length, greaterThanOrEqualTo(100));
      expect(nudgeLines.map((l) => l.title).toSet().length, nudgeLines.length);
      for (final l in nudgeLines) {
        expect(l.title.length, lessThanOrEqualTo(40), reason: l.title);
        expect(l.body.length, lessThanOrEqualTo(60), reason: l.body);
      }
    });

    test('every time slot has lines to choose from', () {
      for (final s in NudgeSlot.values) {
        expect(nudgeLines.where((l) => l.slot == s), isNotEmpty, reason: '$s');
      }
    });
  });

  group('plan', () {
    test('one nudge a day inside the window, in the right slot', () {
      final plan = planNudges(now: morning, salt: 42);
      expect(plan, hasLength(14));
      for (final n in plan) {
        final minute = n.at.hour * 60 + n.at.minute;
        expect(minute, inInclusiveRange(600, 1170));
        final weekend =
            n.at.weekday == DateTime.saturday ||
            n.at.weekday == DateTime.sunday;
        expect(
          n.line.slot == slotFor(n.at) ||
              n.line.slot == NudgeSlot.any ||
              (weekend && n.line.slot == NudgeSlot.weekend),
          isTrue,
          reason: '${n.at} got a ${n.line.slot} line',
        );
      }
      expect(plan.map((n) => n.line.title).toSet(), hasLength(14));
    });

    test('planning again the same day gives the same nudges', () {
      final a = planNudges(now: morning, salt: 7);
      final b = planNudges(now: morning.add(const Duration(hours: 1)), salt: 7);
      expect(b.first.at, a.first.at);
      expect(b.first.line.title, a.first.line.title);
      final other = planNudges(now: morning, salt: 8);
      expect(
        other.map((n) => n.at).toList(),
        isNot(a.map((n) => n.at).toList()),
        reason: 'another install nudges at other times',
      );
    });

    test('today is skipped once logged, or when its time has passed', () {
      final skipped = planNudges(now: morning, salt: 42, skipToday: true);
      expect(skipped, hasLength(13));
      expect(skipped.first.at.day, 24);
      final late = planNudges(now: DateTime(2026, 11, 23, 21), salt: 42);
      expect(late.first.at.day, 24);
    });

    test('lines only repeat once a slot runs out', () {
      final few = [
        (slot: NudgeSlot.any, title: 'A', body: 'a'),
        (slot: NudgeSlot.any, title: 'B', body: 'b'),
      ];
      final plan = planNudges(now: morning, salt: 1, days: 4, lines: few);
      expect(plan.take(2).map((n) => n.line.title).toSet(), {'A', 'B'});
      expect(plan, hasLength(4));
    });
  });

  group('settings', () {
    test('nudges stay inside a custom window', () {
      final plan = planNudges(
        now: morning,
        salt: 3,
        startMinute: 13 * 60,
        endMinute: 14 * 60,
      );
      expect(plan, hasLength(14));
      for (final n in plan) {
        final minute = n.at.hour * 60 + n.at.minute;
        expect(minute, inInclusiveRange(13 * 60, 14 * 60));
      }
    });

    test('weekdays only leaves out Saturdays and Sundays', () {
      final plan = planNudges(now: morning, salt: 3, weekdaysOnly: true);
      expect(plan, hasLength(10));
      for (final n in plan) {
        expect(n.at.weekday, lessThanOrEqualTo(DateTime.friday));
      }
    });

    test('the window is saved, and one under an hour is refused', () async {
      await DatabaseService.openInMemoryForTesting();
      final s = NudgeService();
      expect((await s.settings()).startMinute, NudgeService.defaultStart);
      await s.setWindow(9 * 60, 12 * 60);
      final saved = await s.settings();
      expect((saved.startMinute, saved.endMinute), (540, 720));
      expect(() => s.setWindow(600, 630), throwsArgumentError);
      // A broken saved window falls back to the default.
      await PrefsService().set(NudgeService.endKey, '500');
      expect((await s.settings()).startMinute, NudgeService.defaultStart);
    });
  });

  group('backing off', () {
    test('daily, then every other day, then every third, then weekly', () {
      expect([
        for (var d = 0; d < 3; d++) nudgeOnQuietDay(d),
      ], everyElement(true));
      expect(
        [for (var d = 3; d < 7; d++) nudgeOnQuietDay(d)],
        [false, true, false, true],
      );
      expect(
        [for (var d = 7; d < 13; d++) nudgeOnQuietDay(d)],
        [false, false, true, false, false, true],
      );
      expect(nudgeOnQuietDay(21), isTrue);
      expect(nudgeOnQuietDay(24), isFalse);
      expect(nudgeOnQuietDay(28), isTrue);
    });

    test('active today: daily for a few days, then thinning out', () {
      // The plan assumes no further activity; a new entry plans again.
      final plan = planNudges(now: morning, salt: 5, lastActive: morning);
      expect(plan.map((n) => n.at.day), [23, 24, 25, 26, 28, 30, 3, 6]);
    });

    test('a quiet user gets fewer, and they keep going further out', () {
      // Last active 10 days ago.
      final plan = planNudges(
        now: morning,
        salt: 5,
        days: 14,
        lastActive: DateTime(2026, 11, 13),
      );
      // Quiet days 9..22 -> 9, 12, 15, 18, 21.
      expect(plan.map((n) => n.at.day), [23, 26, 29, 2, 5]);
    });
  });

  group('personal lines', () {
    final day = DateTime(2026, 11, 24);
    NudgeNumbers numbers({
      double before = 0,
      double spent = 0,
      double budget = 0,
      ({String name, double spent, double limit})? category,
    }) => (
      spentDayBefore: before,
      monthSpent: spent,
      monthBudget: budget,
      category: category,
    );

    test('nothing to say without numbers', () {
      expect(personalLines(numbers(), day), isEmpty);
    });

    test('yesterday, budget left and a busy category', () {
      final lines = personalLines(
        numbers(
          before: 1240,
          spent: 17000,
          budget: 20000,
          category: (name: 'Food', spent: 2200, limit: 3000),
        ),
        day,
      );
      expect(lines.map((l) => l.title), [
        '₹1,240 spent yesterday',
        '₹3,000 left this month',
        '₹800 left for Food',
      ]);
      expect(lines[1].body, startsWith('7 days left'));
      for (final l in lines) {
        expect(l.title.length, lessThanOrEqualTo(40));
        expect(l.body.length, lessThanOrEqualTo(60), reason: l.body);
      }
    });

    test('over budget says so; a quiet category is left out', () {
      final lines = personalLines(
        numbers(
          spent: 21500,
          budget: 20000,
          category: (name: 'Food', spent: 500, limit: 3000),
        ),
        DateTime(2026, 11, 30),
      );
      expect(lines.map((l) => l.title), ['Over budget by ₹1,500']);
    });

    test('the first nudge quotes the numbers, the rest stay generic', () {
      final mine = [
        (slot: NudgeSlot.any, title: '₹1,240 spent yesterday', body: 'x'),
      ];
      final plan = planNudges(now: morning, salt: 9, personal: mine);
      expect(plan.first.line.title, '₹1,240 spent yesterday');
      expect(
        plan.skip(1).where((n) => n.line.title == '₹1,240 spent yesterday'),
        isEmpty,
      );
    });
  });

  test('a spend today counts; tomorrow does not', () async {
    final db = await DatabaseService.openInMemoryForTesting();
    final s = NudgeService();
    expect(await s.spentToday(morning), isFalse);
    await db.insert(
      'expenses',
      Expense(
        amount: 40,
        category: ExpenseCategory.food,
        timestamp: DateTime(2026, 11, 24, 9),
      ).toMap(),
    );
    expect(await s.spentToday(morning), isFalse);
    expect(await s.spentToday(DateTime(2026, 11, 24, 12)), isTrue);
  });
}
