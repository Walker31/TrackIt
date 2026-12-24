import 'package:flutter/foundation.dart';
import 'coalescing_runner.dart';
import 'database_service.dart';
import 'notification_service.dart';
import 'nudge_service.dart';
import 'prefs_service.dart';
import 'progress_service.dart';
import 'recurring_service.dart';
import 'reminder_plan.dart';

/// The daily check-in: at a time the user picks, skipped on days they've
/// already logged something, mentioning their workout streak.
///
/// Local notifications can't check a condition when they fire, so the next
/// two weeks are scheduled as single notifications and today's is left out
/// once something is logged. [reschedule] runs on start and after logging.
///
/// It also plans the other reminders (bills and nudges), so that no two
/// arrive together; see [plan].
class ReminderService {
  static const _base = 7000;
  static const _days = 14;
  static const _legacyDailyId = 1;

  final PrefsService _prefs = PrefsService();

  Future<bool> enabled() => _prefs.getBool(PrefsService.reminderEnabled, true);

  /// (hour, minute); 8 PM by default.
  Future<(int, int)> time() async {
    final raw = await _prefs.get(PrefsService.reminderTime) ?? '20:00';
    final parts = raw.split(':');
    return (
      int.tryParse(parts.first) ?? 20,
      int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0,
    );
  }

  Future<void> setEnabled(bool on) async {
    await _prefs.setBool(PrefsService.reminderEnabled, on);
    await reschedule();
  }

  Future<void> setTime(int hour, int minute) async {
    await _prefs.set(
      PrefsService.reminderTime,
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}',
    );
    await reschedule();
  }

  /// Whether anything (an expense or a completed set) was logged on [day].
  Future<bool> loggedOn(DateTime day) async {
    final db = await DatabaseService().getDatabase();
    final key = DateTime(day.year, day.month, day.day).toIso8601String();
    final next = DateTime(day.year, day.month, day.day + 1).toIso8601String();
    final rows = await db.rawQuery(
      '''
      SELECT
        (SELECT COUNT(*) FROM expenses WHERE timestamp >= ? AND timestamp < ?)
        + (SELECT COUNT(*) FROM sets s
             JOIN exercises e ON e.id = s.exercise_id
             JOIN workouts w ON w.id = e.workout_id
           WHERE s.is_completed = 1 AND w.timestamp >= ? AND w.timestamp < ?)
        AS n
      ''',
      [key, next, key, next],
    );
    return ((rows.first['n'] as int?) ?? 0) > 0;
  }

  // One pass at a time: overlapping passes (start-up and a new entry, say)
  // could otherwise put back a reminder the other had just dropped.
  static final _runner = CoalescingRunner(() => ReminderService()._apply());

  /// Plans every reminder again: bills, the check-in and the nudges. Runs
  /// on start, when an entry changes and when a reminder setting changes.
  Future<void> reschedule() => _runner.run();

  Future<void> _apply() async {
    try {
      final planned = await plan();
      final notifications = NotificationService();
      for (final r in planned) {
        // Scheduling an id again replaces it.
        await notifications.scheduleOnce(
          id: r.id,
          title: r.title,
          body: r.body,
          at: r.at,
          payload: r.payload,
          channelId: r.channelId,
          channelName: r.channelName,
        );
      }
      final kept = {for (final r in planned) r.id};
      for (final id in [
        _legacyDailyId,
        for (var i = 0; i < _days; i++) _base + i,
        ...NudgeService.ids,
        ...RecurringService.reminderIds,
      ]) {
        if (!kept.contains(id)) await notifications.cancel(id);
      }
    } catch (e) {
      debugPrint('ReminderService: $e');
    }
  }

  /// Everything to schedule from [now] on, never two within [reminderGap].
  /// Bills come first, then the check-in, then nudges: on an evening with a
  /// bill reminder that one also asks to log the day, and a nudge too near
  /// either is left out.
  Future<List<PlannedReminder>> plan({DateTime? now}) async {
    final at = now ?? DateTime.now();
    // Today's bill reminder counts even once it has gone out.
    final bills = await RecurringService().billReminders(now: at);
    final billTimes = [for (final b in bills) b.at];

    final checkIns = <PlannedReminder>[];
    final askToLog = <DateTime>{};
    if (await enabled()) {
      final (hour, minute) = await time();
      final skipToday = await loggedOn(at);
      final streak = await ProgressService().streak(now: at);
      for (var i = 0; i < _days; i++) {
        if (i == 0 && skipToday) continue;
        final when = DateTime(at.year, at.month, at.day + i, hour, minute);
        if (tooClose(when, billTimes)) {
          askToLog.addAll(billTimes.where((b) => tooClose(when, [b])));
          continue;
        }
        checkIns.add((
          id: _base + i,
          at: when,
          title: 'Time for a quick check-in',
          body: i == 0 && streak > 1
              ? 'Keep your $streak-day streak going: log today\'s spending '
                    'or workout.'
              : 'Log today\'s spending and workout. It takes a minute.',
          payload: null,
          channelId: 'daily_reminder_channel',
          channelName: 'Daily check-in',
        ));
      }
    }

    final nudges = await NudgeService().plan(
      now: at,
      avoid: [...billTimes, for (final c in checkIns) c.at],
    );
    return [
      for (final b in bills)
        askToLog.contains(b.at)
            ? (
                id: b.id,
                at: b.at,
                title: b.title,
                body: '${b.body} Remember to log today too.',
                payload: b.payload,
                channelId: b.channelId,
                channelName: b.channelName,
              )
            : b,
      ...checkIns,
      ...nudges,
    ].where((r) => r.at.isAfter(at)).toList();
  }
}
