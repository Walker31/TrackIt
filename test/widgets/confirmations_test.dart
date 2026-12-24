import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:trackit/models/expenses.dart';
import 'package:trackit/models/workouts.dart';
import 'package:trackit/providers/workout_provider.dart';
import 'package:trackit/services/app_mode_service.dart';
import 'package:trackit/services/database_service.dart';
import 'package:trackit/widgets/confirm_account_switch.dart';
import 'package:trackit/widgets/wallet/add_group_expense_sheet.dart';
import 'package:trackit/widgets/wallet/create_group_sheet.dart';
import 'package:trackit/widgets/wallet/recurring_rule_sheet.dart';
import 'package:trackit/widgets/wallet/settle_up_sheet.dart';
import 'package:trackit/widgets/workouts/routine_selector.dart';

import 'add_expense_sheet_test.dart' show settleIo;

class _FakeWorkouts extends ChangeNotifier implements WorkoutProvider {
  @override
  final Workout? todayWorkout;
  @override
  final List<Routine> routines;
  int started = 0;
  _FakeWorkouts(this.todayWorkout, this.routines);

  @override
  Future<void> startWorkoutFromRoutine(Routine routine) async => started++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() async => DatabaseService.openInMemoryForTesting());

  Future<void> openSheet(WidgetTester tester, Widget sheet) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => sheet,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settleIo(tester);
  }

  final members = [
    GroupMember(id: 1, groupId: 1, username: 'asha'),
    GroupMember(id: 2, groupId: 1, username: 'ravi'),
  ];
  final sheets = <String, Widget Function()>{
    'event expense': () => AddGroupExpenseSheet(
      group: Group(
        id: 1,
        name: 'Goa',
        createdAt: DateTime(2026, 12, 1),
        members: members,
      ),
      defaultPayerMemberId: 1,
      onAdd: (_) async {},
    ),
    'settle up': () => SettleUpSheet(
      currentMemberId: 1,
      members: members,
      balances: const [],
      onSettle: (_, _, _) async {},
    ),
    'new event': () => CreateGroupSheet(onCreate: (_, _) async {}),
    'recurring': () => const RecurringRuleSheet(),
  };
  for (final MapEntry(key: name, value: build) in sheets.entries) {
    testWidgets('$name: closing asks only once something is typed', (
      tester,
    ) async {
      final sheet = build();
      final shown = find.byWidget(sheet);
      await openSheet(tester, sheet);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(shown, findsNothing, reason: 'untouched: closes');

      await tester.tap(find.text('open'));
      await settleIo(tester);
      await tester.enterText(find.byType(TextField).last, '25');
      await tester.pump();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('Discard this entry?'), findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(shown, findsOneWidget);

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(shown, findsNothing);
    });
  }

  testWidgets('starting a routine over today\'s workout asks', (tester) async {
    final routine = Routine(id: 1, name: 'Upper', type: WorkoutType.push);
    Future<_FakeWorkouts> pump(List<Exercise> today) async {
      final p = _FakeWorkouts(
        Workout(
          type: WorkoutType.push,
          timestamp: DateTime(2026, 12, 1),
          exercises: today,
        ),
        [routine],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RoutineSelector(provider: p, onCreateRoutine: () {}),
          ),
        ),
      );
      await tester.tap(find.text('Upper'));
      await tester.pumpAndSettle();
      return p;
    }

    expect((await pump([])).started, 1, reason: 'nothing to replace');

    final busy = await pump([
      Exercise(workoutId: 1, name: 'Squat', muscleGroup: 'Legs'),
    ]);
    expect(busy.started, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(busy.started, 0);
    await tester.tap(find.text('Upper'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(busy.started, 1);
  });

  testWidgets('signing in as someone else warns; the same account does not', (
    tester,
  ) async {
    await tester.runAsync(() => AppModeService().adoptAccount('asha'));
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    bool? answer;
    confirmAccountSwitch(context, 'asha').then((v) => answer = v);
    await settleIo(tester);
    expect(answer, isTrue);

    answer = null;
    confirmAccountSwitch(context, 'ravi').then((v) => answer = v);
    await settleIo(tester);
    expect(find.text('Switch to ravi?'), findsOneWidget);
    expect(find.textContaining("asha's data will be removed"), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(answer, isFalse);
  });
}
