import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:trackit/router.dart';
import 'package:trackit/services/app_mode_service.dart';
import 'package:trackit/services/database_service.dart';
import 'package:trackit/providers/app_providers.dart';
import 'package:trackit/services/notification_service.dart';
import 'package:trackit/services/reminder_service.dart';
import 'package:trackit/services/sync_triggers.dart';

import 'theme/app_theme.dart';
import 'theme/app_colors.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Flutter web only builds the accessibility tree after a hidden "Enable
  // accessibility" button is pressed, so screen readers see a blank page.
  // Build it from the start. Native platforms turn it on when needed.
  if (kIsWeb) SemanticsBinding.instance.ensureSemantics();

  // The bundled Inter font is under the SIL Open Font License, which has to
  // travel with it.
  LicenseRegistry.addLicense(() async* {
    final license = await rootBundle.loadString('assets/fonts/inter/OFL.txt');
    yield LicenseEntryWithLineBreaks(const ['Inter'], license);
  });

  // Initialize services
  await DatabaseService.initialize();

  // Initialize database before running the app
  await DatabaseService().getDatabase();
  await AppModeService().load();
  await NotificationService().initialize();

  // Upload offline changes on reconnect, on returning to the app, and on a
  // backoff while the server is unreachable. Lives as long as the app.
  SyncTriggers.forApp().start();

  // The daily check-in, at the user's time, skipped once they've logged.
  ReminderService().reschedule();

  runApp(const ProviderScope(child: App()));
}

Brightness? _lastBrightness;

/// Marks every element dirty so the next frame repaints with the new palette.
void _rebuildAll() {
  void visit(Element element) {
    element.markNeedsBuild();
    element.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
}

class App extends ConsumerWidget {
  const App({super.key});

  // This widget is the root of your application.
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final goRouter = ref.watch(routerProvider);
    final themeMode = ref.watch(themeModeProvider);

    final platformBrightness = MediaQuery.platformBrightnessOf(context);
    final effectiveBrightness = switch (themeMode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system => platformBrightness,
    };
    if (effectiveBrightness != _lastBrightness) {
      final switched = _lastBrightness != null;
      _lastBrightness = effectiveBrightness;
      AppColors.sync(effectiveBrightness);
      // AppColors getters aren't an InheritedWidget, so widgets that read
      // them (and don't depend on Theme) would keep the old palette.
      if (switched) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _rebuildAll());
      }
    }

    return MaterialApp.router(
      debugShowCheckedModeBanner: false,
      title: 'TrackIt',
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      routerConfig: goRouter,
      // Honour the system font size up to 2x, the largest Android and iOS
      // offer outside accessibility zoom. Screens switch to stacked layouts
      // from 1.3x (see isLargeText); test/widgets/large_text_test.dart
      // checks every main screen fits at 2x on a small phone.
      builder: (context, child) {
        final scaler = MediaQuery.textScalerOf(
          context,
        ).clamp(minScaleFactor: 0.85, maxScaleFactor: 2.0);
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: scaler),
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: AppTheme.systemBars(effectiveBrightness),
            child: child!,
          ),
        );
      },
    );
  }
}
