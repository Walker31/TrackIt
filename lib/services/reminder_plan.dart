/// One notification to schedule.
typedef PlannedReminder = ({
  int id,
  DateTime at,
  String title,
  String body,
  String? payload,
  String channelId,
  String channelName,
});

/// The least time between two reminders. Android may hold an inexact alarm
/// back for up to an hour to save battery, so reminders planned closer than
/// this can arrive together.
const reminderGap = Duration(hours: 2);

/// Whether [at] is within [reminderGap] of any of [others].
bool tooClose(DateTime at, Iterable<DateTime> others) =>
    others.any((o) => at.difference(o).abs() < reminderGap);
