import 'dart:math';

import 'package:flutter/foundation.dart';

import '../utils/format.dart';
import 'catalog_service.dart';
import 'database_service.dart';
import 'expense_service.dart';
import 'nudge_lines.dart';
import 'prefs_service.dart';
import 'reminder_plan.dart';
import 'reminder_service.dart';

/// One planned nudge.
typedef PlannedNudge = ({DateTime at, NudgeLine line});

/// The slot a time of day falls in.
NudgeSlot slotFor(DateTime t) => t.hour < 12
    ? NudgeSlot.morning
    : t.hour < 15
    ? NudgeSlot.lunch
    : t.hour < 18
    ? NudgeSlot.afternoon
    : NudgeSlot.evening;

/// Whether to nudge on a day [quietDays] days after the last time the user
/// added something or tapped a nudge. Daily at first, then every other day
/// after 3 quiet days, every third day after a week, weekly after 3 weeks,
/// so someone who has gone quiet is reminded now and then rather than
/// nagged into switching nudges off.
bool nudgeOnQuietDay(int quietDays) {
  if (quietDays < 3) return true;
  if (quietDays < 7) return quietDays.isEven;
  if (quietDays < 21) return quietDays % 3 == 0;
  return quietDays % 7 == 0;
}

/// A nudge a day for [days] days from [now]: a random minute between
/// [startMinute] and [endMinute] (minutes after midnight), a line that fits
/// that time (weekend lines on Saturdays and Sundays), no line twice in the
/// plan. Each day's choice comes from [salt] and the date, so planning again
/// the same day gives the same time and line. Times already past, and today
/// when [skipToday], are left out; so are Saturdays and Sundays when
/// [weekdaysOnly], and times too close to another reminder in [avoid].
///
/// [lastActive] is the last day the user added something or tapped a nudge;
/// days after it thin out (see [nudgeOnQuietDay]). The first nudge uses one
/// of [personal] (lines built from the user's own numbers) when given.
List<PlannedNudge> planNudges({
  required DateTime now,
  required int salt,
  int days = 14,
  int startMinute = 10 * 60,
  int endMinute = 19 * 60 + 30,
  bool skipToday = false,
  bool weekdaysOnly = false,
  DateTime? lastActive,
  List<DateTime> avoid = const [],
  List<NudgeLine> personal = const [],
  List<NudgeLine> lines = nudgeLines,
}) {
  final out = <PlannedNudge>[];
  final used = <int>{};
  final active = lastActive == null
      ? null
      : DateTime(lastActive.year, lastActive.month, lastActive.day);
  for (var i = 0; i < days; i++) {
    final day = DateTime(now.year, now.month, now.day + i);
    final seed = salt ^ (day.year * 10000 + day.month * 100 + day.day);
    final rng = Random(seed);
    final minute =
        startMinute + rng.nextInt(max(1, endMinute - startMinute + 1));
    final at = DateTime(
      day.year,
      day.month,
      day.day,
      minute ~/ 60,
      minute % 60,
    );
    final weekend =
        day.weekday == DateTime.saturday || day.weekday == DateTime.sunday;
    final slot = slotFor(at);
    bool fits(NudgeLine l) =>
        l.slot == slot ||
        l.slot == NudgeSlot.any ||
        (weekend && l.slot == NudgeSlot.weekend);
    var pool = [
      for (var j = 0; j < lines.length; j++)
        if (fits(lines[j]) && !used.contains(j)) j,
    ];
    if (pool.isEmpty) {
      pool = [
        for (var j = 0; j < lines.length; j++)
          if (fits(lines[j])) j,
      ];
    }
    final pick = pool[rng.nextInt(pool.length)];
    used.add(pick);
    if (!at.isAfter(now)) continue;
    if (i == 0 && skipToday) continue;
    if (weekdaysOnly && weekend) continue;
    if (tooClose(at, avoid)) continue;
    if (active != null) {
      // Calendar days, so a clock change doesn't shift the count.
      final quiet =
          DateTime.utc(day.year, day.month, day.day)
              .difference(DateTime.utc(active.year, active.month, active.day))
              .inDays -
          1;
      if (quiet > 0 && !nudgeOnQuietDay(quiet)) continue;
    }
    final line = out.isEmpty && personal.isNotEmpty
        ? personal[rng.nextInt(personal.length)]
        : lines[pick];
    out.add((at: at, line: line));
  }
  return out;
}

/// The numbers personal nudges are built from, as of the day a nudge goes
/// out.
typedef NudgeNumbers = ({
  /// Spent the day before the nudge.
  double spentDayBefore,

  /// Spent so far in the nudge's month, and that month's budget (0 = none).
  double monthSpent,
  double monthBudget,

  /// The category budget most used so far: name, spent, limit.
  ({String name, double spent, double limit})? category,
});

/// Lines from the user's own numbers for a nudge on [day]. Empty when
/// there is nothing worth saying.
List<NudgeLine> personalLines(NudgeNumbers n, DateTime day) {
  final out = <NudgeLine>[];
  final lastDay = DateTime(day.year, day.month + 1, 0).day;
  final daysLeft = lastDay - day.day + 1;
  final dayWord = daysLeft == 1 ? 'Last day' : '$daysLeft days left';

  if (n.spentDayBefore > 0) {
    out.add((
      slot: NudgeSlot.any,
      title:
          '${formatRupees(n.spentDayBefore.roundToDouble())} spent yesterday',
      body: 'Anything to add for today?',
    ));
  }
  if (n.monthBudget > 0) {
    final left = n.monthBudget - n.monthSpent;
    if (left > 0) {
      out.add((
        slot: NudgeSlot.any,
        title: '${formatRupees(left.roundToDouble())} left this month',
        body: '$dayWord. Add today\'s spends to keep it honest.',
      ));
    } else {
      out.add((
        slot: NudgeSlot.any,
        title: 'Over budget by ${formatRupees((-left).roundToDouble())}',
        body: 'Logging every spend shows where it goes.',
      ));
    }
  }
  final c = n.category;
  if (c != null && c.limit > 0 && c.spent >= c.limit / 2) {
    final left = c.limit - c.spent;
    if (left > 0) {
      out.add((
        slot: NudgeSlot.any,
        title: '${formatRupees(left.roundToDouble())} left for ${c.name}',
        body: 'Of your ${formatRupees(c.limit)} budget. $dayWord.',
      ));
    }
  }
  return out;
}

/// When nudges may go out.
typedef NudgeSettings = ({int startMinute, int endMinute, bool weekdaysOnly});

/// A friendly reminder at a random time each day to log spending, skipped
/// once something is logged that day. Tapping it opens "add expense".
class NudgeService {
  static const enabledKey = 'nudges_enabled';
  static const startKey = 'nudge_start_minute';
  static const endKey = 'nudge_end_minute';
  static const weekdaysKey = 'nudge_weekdays_only';
  static const _saltKey = 'nudge_salt';
  static const _tapKey = 'nudge_last_tap';
  static const _sinceKey = 'nudge_since';
  static const _base = 7100;
  static const _days = 14;

  static const defaultStart = 10 * 60;
  static const defaultEnd = 19 * 60 + 30;

  /// The window must be at least this long, so the random time means
  /// something.
  static const minWindow = 60;

  final PrefsService _prefs = PrefsService();

  Future<bool> enabled() => _prefs.getBool(enabledKey, true);

  Future<void> setEnabled(bool on) async {
    await _prefs.setBool(enabledKey, on);
    // Switching back on starts the quiet-day count afresh.
    if (on) await _prefs.set(_sinceKey, _date(DateTime.now()));
    await ReminderService().reschedule();
  }

  Future<NudgeSettings> settings() async {
    final (start, end, weekdays) = await (
      _prefs.getInt(startKey, defaultStart),
      _prefs.getInt(endKey, defaultEnd),
      _prefs.getBool(weekdaysKey, false),
    ).wait;
    final ok = start >= 0 && end < 24 * 60 && end - start >= minWindow;
    return (
      startMinute: ok ? start : defaultStart,
      endMinute: ok ? end : defaultEnd,
      weekdaysOnly: weekdays,
    );
  }

  /// Save the window; throws [ArgumentError] when it is under an hour.
  Future<void> setWindow(int startMinute, int endMinute) async {
    if (endMinute - startMinute < minWindow) {
      throw ArgumentError('Leave at least an hour between start and end.');
    }
    await _prefs.set(startKey, '$startMinute');
    await _prefs.set(endKey, '$endMinute');
    await ReminderService().reschedule();
  }

  Future<void> setWeekdaysOnly(bool on) async {
    await _prefs.setBool(weekdaysKey, on);
    await ReminderService().reschedule();
  }

  /// A nudge was tapped: the user is listening, so nudge daily again.
  Future<void> recordTap({DateTime? now}) =>
      _prefs.set(_tapKey, _date(now ?? DateTime.now()));

  /// A per-install number, so devices don't all nudge at the same minute.
  Future<int> _salt() async {
    final saved = int.tryParse(await _prefs.get(_saltKey) ?? '');
    if (saved != null) return saved;
    final salt = Random().nextInt(1 << 30);
    await _prefs.set(_saltKey, '$salt');
    return salt;
  }

  /// Whether an expense was added for today already.
  Future<bool> spentToday(DateTime now) async {
    final db = await DatabaseService().getDatabase();
    final start = DateTime(now.year, now.month, now.day).toIso8601String();
    final end = DateTime(now.year, now.month, now.day + 1).toIso8601String();
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS n FROM expenses WHERE timestamp >= ? AND timestamp < ?',
      [start, end],
    );
    return ((rows.first['n'] as int?) ?? 0) > 0;
  }

  /// The last day the user added something (up to today) or tapped a
  /// nudge, or when nudges were switched on, whichever is latest.
  Future<DateTime?> lastActive(DateTime now) async {
    final db = await DatabaseService().getDatabase();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final rows = await db.rawQuery(
      'SELECT MAX(timestamp) AS t FROM expenses WHERE timestamp < ?',
      [tomorrow.toIso8601String()],
    );
    final dates = [
      DateTime.tryParse(rows.first['t'] as String? ?? ''),
      DateTime.tryParse(await _prefs.get(_tapKey) ?? ''),
      DateTime.tryParse(await _prefs.get(_sinceKey) ?? ''),
    ].whereType<DateTime>();
    if (dates.isEmpty) {
      // First run: count from today.
      await _prefs.set(_sinceKey, _date(now));
      return DateTime(now.year, now.month, now.day);
    }
    return dates.reduce((a, b) => a.isAfter(b) ? a : b);
  }

  /// The numbers for a nudge on [day], or null on failure.
  Future<NudgeNumbers?> numbersFor(DateTime day) async {
    try {
      final db = await DatabaseService().getDatabase();
      final start = DateTime(day.year, day.month, day.day - 1);
      final end = DateTime(day.year, day.month, day.day);
      final month = DateTime(day.year, day.month);
      final catalog = CatalogService();
      final expenses = ExpenseService();
      final (
        before,
        monthSpent,
        budget,
        byCategory,
        budgets,
        categories,
      ) = await (
        db.rawQuery(
          "SELECT COALESCE(SUM(amount), 0) AS total FROM expenses "
          "WHERE type != 'income' AND timestamp >= ? AND timestamp < ?",
          [start.toIso8601String(), end.toIso8601String()],
        ),
        expenses.getMonthlyTotal(day.year, day.month),
        expenses.getMonthlyBudget(),
        catalog.getMonthlySpendByCategory(month),
        catalog.getBudgetsForMonth(month),
        catalog.getCategories(),
      ).wait;
      final names = {for (final c in categories) c.id: c.name};
      ({String name, double spent, double limit})? top;
      var topShare = 0.0;
      for (final b in budgets) {
        if (b.limitAmount <= 0) continue;
        final spent = byCategory[b.categoryId] ?? 0;
        final share = spent / b.limitAmount;
        if (share > topShare) {
          topShare = share;
          top = (
            name: names[b.categoryId] ?? 'this category',
            spent: spent,
            limit: b.limitAmount,
          );
        }
      }
      return (
        spentDayBefore: (before.first['total'] as num).toDouble(),
        monthSpent: monthSpent,
        monthBudget: budget,
        category: top,
      );
    } catch (e) {
      debugPrint('NudgeService numbers: $e');
      return null;
    }
  }

  /// Notification ids nudges use.
  static Iterable<int> get ids => Iterable.generate(_days, (i) => _base + i);

  /// The nudges to send from [now] on, keeping clear of the [avoid] times.
  Future<List<PlannedReminder>> plan({
    required DateTime now,
    List<DateTime> avoid = const [],
  }) async {
    if (!await enabled()) return const [];
    final (salt, skipToday, active, s) = await (
      _salt(),
      spentToday(now),
      lastActive(now),
      settings(),
    ).wait;
    List<PlannedNudge> pick({List<NudgeLine> personal = const []}) =>
        planNudges(
          now: now,
          salt: salt,
          days: _days,
          startMinute: s.startMinute,
          endMinute: s.endMinute,
          skipToday: skipToday,
          weekdaysOnly: s.weekdaysOnly,
          lastActive: active,
          avoid: avoid,
          personal: personal,
        );
    var nudges = pick();
    // The first nudge can quote the user's own numbers; they are fresh
    // because planning runs again whenever something is added.
    if (nudges.isNotEmpty) {
      final numbers = await numbersFor(nudges.first.at);
      if (numbers != null) {
        nudges = pick(personal: personalLines(numbers, nudges.first.at));
      }
    }
    final today = DateTime.utc(now.year, now.month, now.day);
    return [
      for (final n in nudges)
        (
          id:
              _base +
              DateTime.utc(
                n.at.year,
                n.at.month,
                n.at.day,
              ).difference(today).inDays,
          at: n.at,
          title: n.line.title,
          body: n.line.body,
          payload: 'add_expense',
          channelId: 'nudges_channel',
          channelName: 'Spending nudges',
        ),
    ];
  }

  static String _date(DateTime d) =>
      DateTime(d.year, d.month, d.day).toIso8601String();
}
