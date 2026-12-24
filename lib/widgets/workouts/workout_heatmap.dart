import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_text_styles.dart';
import '../app_card.dart';

/// Weeks shown, including the current one: a full year.
const heatmapWeeks = 53;

/// The Sunday the grid starts on when it ends in [today]'s week.
DateTime heatmapStart(DateTime today) => DateTime(
  today.year,
  today.month,
  today.day - today.weekday % 7 - (heatmapWeeks - 1) * 7,
);

/// A year of training at a glance: one square per day, one column per week,
/// filled when a workout was added that day. Tap a square to see its date.
class WorkoutHeatmap extends StatefulWidget {
  /// Days with a workout, as local midnights.
  final Set<DateTime> days;

  /// Defaults to the current day.
  final DateTime? today;

  const WorkoutHeatmap({super.key, required this.days, this.today});

  @override
  State<WorkoutHeatmap> createState() => _WorkoutHeatmapState();
}

class _WorkoutHeatmapState extends State<WorkoutHeatmap> {
  static const _gap = 3.0;
  static const _minPitch = 16.0; // square plus gap
  static const _dayLabels = 30.0;
  static const _monthRow = 20.0;

  DateTime? _selected;

  String _caption(int count) {
    final day = _selected;
    if (day != null) {
      final date = DateFormat('EEE d MMM yyyy').format(day);
      return '${widget.days.contains(day) ? 'Workout' : 'No workout'} · $date';
    }
    if (count == 0) return 'Days you add a workout fill in here.';
    return '$count workout ${count == 1 ? 'day' : 'days'} in the last year';
  }

  @override
  Widget build(BuildContext context) {
    final now = widget.today ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = heatmapStart(today);
    final count = widget.days
        .where((d) => !d.isBefore(start) && !d.isAfter(today))
        .length;
    final small = AppTextStyles.bodySm.copyWith(
      fontSize: 10,
      color: AppColors.textSecondary,
    );

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Workout activity', style: AppTextStyles.h3),
          const SizedBox(height: 2),
          Semantics(
            liveRegion: true,
            child: Text(
              _caption(count),
              style: AppTextStyles.bodySm.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ),
          const SizedBox(height: 14),
          // Labels sit beside fixed-height rows, so they can only grow a
          // little; the caption above scales fully.
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.2,
            child: ExcludeSemantics(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // Stretch the squares so a whole number of weeks fills the
                  // width, rather than cutting one off at the edge.
                  final width = constraints.maxWidth - _dayLabels + _gap;
                  final visible = (width ~/ _minPitch).clamp(1, heatmapWeeks);
                  final pitch = width / visible;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: _dayLabels,
                        height: _monthRow + 7 * pitch - _gap,
                        child: Stack(
                          children: [
                            for (final (row, name) in const [
                              (1, 'Mon'),
                              (3, 'Wed'),
                              (5, 'Fri'),
                            ])
                              // Centred on its row, a row taller than the
                              // square so the text has room.
                              Positioned(
                                top: _monthRow + (row - 0.5) * pitch,
                                height: 2 * pitch - _gap,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(name, style: small),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          reverse: true, // open on the latest weeks
                          child: _grid(start, today, pitch, small),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _grid(
    DateTime start,
    DateTime today,
    double pitch,
    TextStyle labelStyle,
  ) {
    final size = Size(heatmapWeeks * pitch - _gap, 7 * pitch - _gap);
    return SizedBox(
      width: size.width,
      height: _monthRow + size.height,
      child: Stack(
        children: [
          for (final (week, label) in _monthLabels(start))
            Positioned(
              left: week * pitch,
              child: Text(label, style: labelStyle),
            ),
          Positioned(
            top: _monthRow,
            child: GestureDetector(
              key: const ValueKey('workout-heatmap-grid'),
              onTapUp: (details) {
                final week = details.localPosition.dx ~/ pitch;
                final row = details.localPosition.dy ~/ pitch;
                final day = DateTime(
                  start.year,
                  start.month,
                  start.day + week * 7 + row,
                );
                if (day.isAfter(today)) return;
                // Tapping the same day again goes back to the total.
                setState(() => _selected = day == _selected ? null : day);
              },
              child: CustomPaint(
                size: size,
                painter: _HeatmapPainter(
                  start: start,
                  pitch: pitch,
                  today: today,
                  days: widget.days,
                  filled: AppColors.workout,
                  empty: AppColors.surfaceVariant,
                  selected: _selected,
                  outline: AppColors.textPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Month names over the first week that starts in each month, leaving out
  /// any without room before the next label or the edge.
  static List<(int, String)> _monthLabels(DateTime start) {
    final labels = <(int, String)>[];
    int? month;
    for (var week = 0; week < heatmapWeeks - 1; week++) {
      final day = DateTime(start.year, start.month, start.day + week * 7);
      if (day.month == month) continue;
      month = day.month;
      if (labels.isNotEmpty && week - labels.last.$1 < 3) labels.removeLast();
      labels.add((week, DateFormat('MMM').format(day)));
    }
    return labels;
  }
}

class _HeatmapPainter extends CustomPainter {
  final DateTime start;
  final double pitch;
  final DateTime today;
  final Set<DateTime> days;
  final Color filled;
  final Color empty;
  final DateTime? selected;
  final Color outline;

  const _HeatmapPainter({
    required this.start,
    required this.pitch,
    required this.today,
    required this.days,
    required this.filled,
    required this.empty,
    required this.selected,
    required this.outline,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cell = pitch - _WorkoutHeatmapState._gap;
    final paint = Paint();
    final border = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = outline;
    for (var i = 0; i < heatmapWeeks * 7; i++) {
      final day = DateTime(start.year, start.month, start.day + i);
      if (day.isAfter(today)) break;
      final square = RRect.fromRectAndRadius(
        Rect.fromLTWH(i ~/ 7 * pitch, i % 7 * pitch, cell, cell),
        const Radius.circular(3),
      );
      paint.color = days.contains(day) ? filled : empty;
      canvas.drawRRect(square, paint);
      if (day == selected) canvas.drawRRect(square.deflate(0.75), border);
    }
  }

  @override
  bool shouldRepaint(_HeatmapPainter old) =>
      old.pitch != pitch ||
      old.days != days ||
      old.today != today ||
      old.selected != selected ||
      old.empty != empty ||
      old.outline != outline;
}
