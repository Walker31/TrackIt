import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trackit/models/expenses.dart';
import 'package:trackit/services/database_service.dart';
import 'package:trackit/widgets/wallet/add_expense_sheet.dart';

import 'add_expense_sheet_test.dart' show settleIo;

void main() {
  setUp(() async => DatabaseService.openInMemoryForTesting());

  /// Opens the sheet as the app does on phones (a modal bottom sheet).
  Future<void> open(
    WidgetTester tester, {
    Expense? initial,
    Future<bool> Function()? onDelete,
  }) async {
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
                builder: (_) => AddExpenseSheet(
                  initial: initial,
                  onAdd: (_) {},
                  onDelete: onDelete,
                ),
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

  final sheet = find.byType(AddExpenseSheet);
  final close = find.byTooltip('Close');

  testWidgets('an empty sheet closes without asking', (tester) async {
    await open(tester);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.text('Discard this entry?'), findsNothing);
    expect(sheet, findsNothing);
  });

  testWidgets('closing with an amount typed asks first', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).at(1), '250');
    await tester.pump();

    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.text('Discard this entry?'), findsOneWidget);

    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget, reason: 'kept open');
    expect(find.text('250'), findsOneWidget, reason: 'nothing lost');

    await tester.tap(close);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
  });

  testWidgets('swiping a filled-in sheet down asks instead of closing', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).at(1), '250');
    await tester.pump();

    await tester.fling(find.text('Add expense'), const Offset(0, 400), 1500);
    await tester.pumpAndSettle();
    expect(find.text('Discard this entry?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
  });

  final existing = Expense(
    id: 3,
    amount: 120,
    category: ExpenseCategory.food,
    timestamp: DateTime(2026, 12, 1, 9),
  );

  testWidgets('an unchanged edit closes without asking; a changed one asks', (
    tester,
  ) async {
    await open(tester, initial: existing);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);

    await open(tester, initial: existing);
    await tester.enterText(find.byType(TextField).at(1), '130');
    await tester.pump();
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
  });

  testWidgets('delete in the edit sheet closes it once deleted', (
    tester,
  ) async {
    var answer = false;
    var asked = 0;
    await open(
      tester,
      initial: existing,
      onDelete: () async {
        asked++;
        return answer;
      },
    );

    await tester.tap(find.byTooltip('Delete expense'));
    await tester.pumpAndSettle();
    expect(asked, 1);
    expect(sheet, findsOneWidget, reason: 'cancelled: stays open');

    answer = true;
    await tester.tap(find.byTooltip('Delete expense'));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
  });

  testWidgets('a new entry has no delete button', (tester) async {
    await open(tester, onDelete: () async => true);
    expect(find.byTooltip('Delete expense'), findsNothing);
  });
}
