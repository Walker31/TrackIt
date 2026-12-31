import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:trackit/pages/splash_screen.dart';
import 'package:trackit/providers/auth_provider.dart';

/// Sign-in status the test controls; nothing touches storage or the network.
class _FakeAuth extends ChangeNotifier implements AuthNotifier {
  @override
  AuthState state;
  _FakeAuth(AuthStatus status) : state = AuthState(status: status);

  void become(AuthStatus status) {
    state = AuthState(status: status);
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<_FakeAuth> pumpSplash(WidgetTester tester, AuthStatus status) async {
    final auth = _FakeAuth(status);
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const SplashScreen()),
        GoRoute(path: '/home', builder: (_, _) => const Text('HOME')),
        GoRoute(path: '/welcome', builder: (_, _) => const Text('WELCOME')),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authProvider.overrideWith((_) => auth)],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    return auth;
  }

  testWidgets('moves on quickly once start-up is done', (tester) async {
    await pumpSplash(tester, AuthStatus.local);
    expect(find.text('TrackIt'), findsOneWidget);
    expect(find.bySemanticsLabel('TrackIt'), findsOneWidget);

    // Shown briefly so it doesn't flash, but well under the old 1.1s wait.
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('HOME'), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget);
  });

  testWidgets('waits for sign-in status, says so when slow', (tester) async {
    final auth = await pumpSplash(tester, AuthStatus.initial);
    final hint = find.text('Getting things ready…');

    await tester.pump(const Duration(seconds: 1));
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(of: hint, matching: find.byType(AnimatedOpacity)),
          )
          .opacity,
      0,
    );
    await tester.pump(const Duration(seconds: 2));
    expect(find.bySemanticsLabel('Made with love by Walker'), findsOneWidget);
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(of: hint, matching: find.byType(AnimatedOpacity)),
          )
          .opacity,
      1,
    );

    // Already past the minimum, so it leaves straight away.
    auth.become(AuthStatus.unauthenticated);
    await tester.pumpAndSettle();
    expect(find.text('WELCOME'), findsOneWidget);
  });
}
