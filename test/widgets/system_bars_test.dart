import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:trackit/theme/app_colors.dart';
import 'package:trackit/theme/app_theme.dart';

/// Android keeps the last navigation bar colour it was given. The app-wide
/// style must replace the splash screen's green once the splash is gone.
void main() {
  testWidgets('the splash green does not outlive the splash', (tester) async {
    Widget app(Widget child) => AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.systemBars(Brightness.light),
      child: child,
    );
    await tester.pumpWidget(
      app(
        AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.light.copyWith(
            systemNavigationBarColor: AppColors.splash,
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
    expect(
      SystemChrome.latestStyle?.systemNavigationBarColor,
      AppColors.splash,
    );

    await tester.pumpWidget(app(const SizedBox.expand()));
    await tester.pump();
    expect(
      SystemChrome.latestStyle?.systemNavigationBarColor,
      AppColors.lightBackground,
    );
    expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.dark);
  });
}
