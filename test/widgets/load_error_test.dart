import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trackit/pages/money_pages.dart';
import 'package:trackit/services/database_service.dart';
import 'package:trackit/widgets/load_error.dart';

import 'add_expense_sheet_test.dart' show settleIo;

void main() {
  late Database db;
  setUp(() async => db = await DatabaseService.openInMemoryForTesting());

  testWidgets('a failed load says so and retries, instead of spinning', (
    tester,
  ) async {
    // Break the query the page runs.
    await tester.runAsync(() => db.execute('DROP TABLE goal_contributions'));
    await tester.pumpWidget(const MaterialApp(home: GoalsPage()));
    await settleIo(tester);

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text("Couldn't load your goals."), findsOneWidget);
    expect(find.text('No goals yet'), findsNothing);

    // Put the table back; Retry now loads the (empty) page.
    await tester.runAsync(
      () => db.execute(
        'CREATE TABLE goal_contributions (id TEXT PRIMARY KEY, '
        'goal_id TEXT NOT NULL, amount REAL NOT NULL, date TEXT NOT NULL, '
        'note TEXT)',
      ),
    );
    await tester.tap(find.text('Retry'));
    await settleIo(tester);
    expect(find.byType(LoadError), findsNothing);
    expect(find.text('No goals yet'), findsOneWidget);
  });
}
