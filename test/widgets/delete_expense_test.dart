import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trackit/models/expenses.dart';
import 'package:trackit/providers/expense_provider.dart';
import 'package:trackit/widgets/wallet/add_expense_sheet.dart';
import 'package:trackit/widgets/wallet/expense_flows.dart';
import 'package:trackit/widgets/wallet/transaction_list.dart';
import 'package:trackit/services/database_service.dart';

import 'add_expense_sheet_test.dart' show settleIo;

/// Records deletes; nothing else touches the database.
class _FakeProvider extends ChangeNotifier implements ExpenseProvider {
  final deleted = <int>[];
  @override
  final List<Expense> monthExpenses;
  _FakeProvider(this.monthExpenses);

  @override
  Category categoryOf(Expense e) => defaultCategories.first;

  @override
  Future<void> deleteExpense(int id) async => deleted.add(id);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Every way to delete a transaction asks first; Cancel keeps it.
void main() {
  setUp(() async => DatabaseService.openInMemoryForTesting());

  final lunch = Expense(
    id: 5,
    amount: 120,
    category: ExpenseCategory.food,
    timestamp: DateTime(2026, 12, 1, 9),
    description: 'Lunch',
  );

  Future<_FakeProvider> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final provider = _FakeProvider([lunch]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TransactionList(
              provider: provider,
              onEdit: (e) => openEditExpense(context, provider, e),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return provider;
  }

  final ways = <String, Future<void> Function(WidgetTester)>{
    'swiping': (t) => t.drag(find.text('Lunch'), const Offset(-700, 0)),
    'long-pressing': (t) => t.longPress(find.text('Lunch')),
    'the edit sheet': (t) async {
      if (find.byType(AddExpenseSheet).evaluate().isEmpty) {
        await t.tap(find.text('Lunch'));
        await settleIo(t);
      }
      await t.tap(find.byTooltip('Delete expense'));
    },
  };

  for (final MapEntry(key: name, value: act) in ways.entries) {
    testWidgets('$name asks before deleting', (tester) async {
      final provider = await pump(tester);
      await act(tester);
      await tester.pumpAndSettle();
      expect(find.text('Delete this expense?'), findsOneWidget);
      expect(provider.deleted, isEmpty);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(provider.deleted, isEmpty);
      expect(find.text('Lunch'), findsWidgets);

      await act(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      // Slide out, collapse, then delete.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(provider.deleted, [5]);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
    });
  }
}
