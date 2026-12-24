import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trackit/models/expenses.dart';
import 'package:trackit/pages/analytics_screen.dart';
import 'package:trackit/pages/body_page.dart';
import 'package:trackit/pages/home_screen.dart';
import 'package:trackit/pages/money_pages.dart';
import 'package:trackit/pages/recurring_page.dart';
import 'package:trackit/pages/settings_page.dart';
import 'package:trackit/pages/wallet_screen.dart';
import 'package:trackit/pages/workouts_screen.dart';
import 'package:trackit/services/database_service.dart';
import 'package:trackit/services/money_service.dart';
import 'package:trackit/theme/app_theme.dart';
import 'package:trackit/widgets/wallet/add_expense_sheet.dart';

import 'add_expense_sheet_test.dart' show settleIo;

/// Every main screen, on a small phone with a large system font, must lay
/// out without clipping ("RenderFlex overflowed").
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Plugins the screens touch that have no implementation under test.
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity'),
    (_) async => ['wifi'],
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
    (_) async => null,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => call.method == 'readAll' ? <String, String>{} : null,
  );

  setUp(() async {
    final db = await DatabaseService.openInMemoryForTesting();
    final bank = Account.create(
      'HDFC Savings Account',
      AccountKind.bank,
      52000,
    );
    await AccountService().save(bank);
    await AccountService().save(
      Account.create('Credit card', AccountKind.card, -4200),
    );
    final goal = await GoalService().create('Goa trip in March', 40000);
    await GoalService().contribute(goal.id, 12500);
    final now = DateTime.now();
    for (var i = 0; i < 6; i++) {
      await db.insert(
        'expenses',
        Expense(
          amount: 1234.5 * (i + 1),
          category: ExpenseCategory.food,
          timestamp: now.subtract(Duration(hours: i * 7)),
          description: 'Dinner with friends at the new place',
          accountId: bank.id,
        ).toMap(),
      );
    }
  });

  final screens = <String, Widget Function()>{
    'Today': () => const HomeScreen(),
    'Wallet': () => const WalletScreen(),
    'Workout': () => const WorkoutsScreen(),
    'Stats': () => const AnalyticsScreen(),
    'Settings': () => const SettingsPage(),
    'Accounts': () => const AccountsPage(),
    'Goals': () => const GoalsPage(),
    'Recurring': () => const RecurringPage(),
    'Body': () => const BodyPage(),
    'Add expense': () => Scaffold(body: AddExpenseSheet(onAdd: (_) {})),
  };

  // Normal size, just under where fixed layouts switch (1.3x), above it,
  // and 2x, the cap in main.dart.
  for (final scale in [1.0, 1.29, 1.5, 2.0]) {
    for (final MapEntry(key: name, value: build) in screens.entries) {
      testWidgets('$name fits at ${scale}x text on a small phone', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final overflows = <String>[];
        final previous = FlutterError.onError;
        FlutterError.onError = (details) {
          final text = details.exceptionAsString();
          if (text.contains('overflowed')) {
            // Where in lib/ the clipped widget was created.
            final where = RegExp(
              r'lib/[\w/]+\.dart:\d+',
            ).firstMatch(details.toString())?.group(0);
            overflows.add('${text.split('\n').first} at $where');
          } else {
            previous?.call(details);
          }
        };
        addTearDown(() => FlutterError.onError = previous);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              home: MediaQuery(
                data: MediaQueryData(
                  size: Size(360, 780),
                  textScaler: TextScaler.linear(scale),
                ),
                child: build(),
              ),
            ),
          ),
        );
        await settleIo(tester);
        // Scroll through, so cards below the fold are laid out too.
        final scrollables = find.byType(Scrollable);
        for (var i = 0; i < 12 && scrollables.evaluate().isNotEmpty; i++) {
          await tester.drag(scrollables.first, const Offset(0, -500));
          await settleIo(tester);
        }
        FlutterError.onError = previous;
        expect(overflows, isEmpty, reason: overflows.toSet().join('\n'));
      });
    }
  }
}
