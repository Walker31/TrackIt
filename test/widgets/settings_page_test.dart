import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:trackit/pages/settings_page.dart';
import 'package:trackit/services/database_service.dart';
import 'package:trackit/theme/app_theme.dart';

import 'add_expense_sheet_test.dart' show settleIo;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async => call.method == 'readAll' ? <String, String>{} : null,
      );

  setUp(() async {
    await DatabaseService.openInMemoryForTesting();
    PackageInfo.setMockInitialValues(
      appName: 'TrackIt',
      packageName: 'trackit',
      version: '3.2.1',
      buildNumber: '2028',
      buildSignature: '',
    );
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const SettingsPage(),
        ),
      ),
    );
    await settleIo(tester);
  }

  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(finder);
    await settleIo(tester);
  }

  testWidgets('Settings shows the installed version', (tester) async {
    await pumpSettings(tester);
    await scrollTo(tester, find.text('Version'));
    // Not Android's versionCode, which carries a per-CPU offset.
    expect(find.text('3.2.1'), findsOneWidget);
  });

  testWidgets('a mistyped UPI ID can be corrected in place', (tester) async {
    await pumpSettings(tester);
    await scrollTo(tester, find.text('UPI ID'));
    await tester.tap(find.text('UPI ID'));
    await settleIo(tester);

    await tester.enterText(find.byType(TextField), 'walker');
    await tester.tap(find.text('Save'));
    await settleIo(tester);
    expect(find.text("That doesn't look like a UPI ID."), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'walker@okaxis');
    await tester.tap(find.text('Save'));
    await settleIo(tester);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('walker@okaxis'), findsOneWidget);
  });
}
