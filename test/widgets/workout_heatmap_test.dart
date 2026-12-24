import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trackit/theme/app_theme.dart';
import 'package:trackit/widgets/workouts/workout_heatmap.dart';

void main() {
  final today = DateTime(2026, 12, 20, 15); // a Sunday: first row

  Future<void> show(WidgetTester tester, Set<DateTime> days) =>
      tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: WorkoutHeatmap(days: days, today: today),
          ),
        ),
      );

  test('grid starts on a Sunday, 52 weeks before this week', () {
    expect(heatmapStart(today), DateTime(2025, 12, 21));
    expect(heatmapStart(DateTime(2026, 12, 19)), DateTime(2025, 12, 14));
  });

  testWidgets('counts workout days, and a tap shows that day', (tester) async {
    await show(tester, {
      DateTime(2026, 12, 20),
      DateTime(2026, 12, 6),
      DateTime(2024, 1, 1), // out of range
    });
    expect(find.text('2 workout days in the last year'), findsOneWidget);

    // Opens scrolled to the latest week: the last column is this week.
    final corner = tester.getTopRight(
      find.byKey(const ValueKey('workout-heatmap-grid')),
    );
    await tester.tapAt(corner + const Offset(-8, 6));
    await tester.pump();
    expect(find.text('Workout · Sun 20 Dec 2026'), findsOneWidget);

    await tester.tapAt(corner + const Offset(-24, 6));
    await tester.pump();
    expect(find.text('No workout · Sun 13 Dec 2026'), findsOneWidget);

    // Tomorrow isn't selectable.
    await tester.tapAt(corner + const Offset(-8, 22));
    await tester.pump();
    expect(find.text('No workout · Sun 13 Dec 2026'), findsOneWidget);

    await tester.tapAt(corner + const Offset(-24, 6));
    await tester.pump();
    expect(find.text('2 workout days in the last year'), findsOneWidget);
  });

  testWidgets('says what it is for when empty', (tester) async {
    await show(tester, const {});
    expect(find.text('Days you add a workout fill in here.'), findsOneWidget);
  });
}
