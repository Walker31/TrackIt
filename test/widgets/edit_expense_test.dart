import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trackit/models/expenses.dart';
import 'package:trackit/services/database_service.dart';
import 'package:trackit/services/money_service.dart';
import 'package:trackit/widgets/wallet/add_expense_sheet.dart';

import 'add_expense_sheet_test.dart' show settleIo;

/// Editing one thing must leave everything else as it was.
void main() {
  setUp(() async => DatabaseService.openInMemoryForTesting());

  final food = defaultCategories.firstWhere((c) => c.name == 'Food & Dining');

  Expense expense({
    String? accountId,
    double amount = 120,
    String? currency,
    double? original,
    DateTime? at,
  }) => Expense(
    id: 3,
    amount: amount,
    category: food.legacy,
    categoryId: food.id,
    timestamp: at ?? DateTime(2026, 12, 1, 9, 30),
    description: 'Lunch',
    paymentMethod: PaymentMethod.upi,
    currency: currency,
    originalAmount: original,
    accountId: accountId,
    recurringId: 'rule',
  );

  Future<Expense? Function()> open(WidgetTester tester, Expense e) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Expense? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) =>
                    AddExpenseSheet(initial: e, onAdd: (x) => saved = x),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settleIo(tester);
    return () => saved;
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('Save changes'));
    await tester.pump();
  }

  Future<Account> account(
    WidgetTester tester,
    String name, {
    bool archived = false,
  }) async {
    final a = Account.create(
      name,
      AccountKind.bank,
      0,
    ).copyWith(archived: archived);
    await tester.runAsync(() => AccountService().save(a));
    return a;
  }

  testWidgets('changing the amount and note keeps the rest', (tester) async {
    final before = expense();
    final result = await open(tester, before);
    await tester.enterText(find.byType(TextField).at(0), 'Dinner');
    await tester.enterText(find.byType(TextField).at(1), '340.5');
    await tester.pump();
    await save(tester);
    expect(result()!.toMap()..remove('updated_at'), {
      ...before.toMap()..remove('updated_at'),
      'amount': 340.5,
      'description': 'Dinner',
    });
  });

  testWidgets('an entry without an account is not given one', (tester) async {
    await account(tester, 'HDFC');
    final result = await open(tester, expense());
    await save(tester);
    expect(result()!.accountId, isNull);
  });

  testWidgets('an archived account stays on the entry', (tester) async {
    await account(tester, 'HDFC');
    final old = await account(tester, 'Old bank', archived: true);
    final result = await open(tester, expense(accountId: old.id));
    await save(tester);
    expect(result()!.accountId, old.id);
  });

  testWidgets('a foreign entry keeps its exact rupee amount', (tester) async {
    // 0.551234 rupees a yen: more digits than the rate field shows.
    final result = await open(
      tester,
      expense(amount: 5512.34, currency: 'JPY', original: 10000),
    );
    await tester.enterText(find.byType(TextField).at(0), 'Ramen');
    await tester.pump();
    await save(tester);
    expect(result()!.description, 'Ramen');
    expect(result()!.amount, 5512.34);
  });

  testWidgets('the date picker opens for a very old entry', (tester) async {
    await open(tester, expense(at: DateTime(2015, 3, 4)));
    await tester.tap(find.text('4 Mar 2015'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(DatePickerDialog), findsOneWidget);
  });
}
