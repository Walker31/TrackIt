import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../providers/auth_provider.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';

/// First screen while sign-in status loads. It continues the phone's own
/// launch screen (android/app/src/main/res/drawable/launch_background.xml
/// and values-v31/styles.xml): the same flat colour and the same mark
/// in the same place, so nothing jumps when Flutter takes over.
/// The name then fades in below, and the app moves on as soon as it is
/// ready.
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen>
    with SingleTickerProviderStateMixin {
  /// Size of the mark's image, margins included; matches the native launch screens.
  static const double logoSize = 160;

  /// Shortest time on screen, so the name doesn't flash past when start-up
  /// is instant. Was a fixed 1.1s after loading; now this is the whole wait.
  static const _minimumShown = Duration(milliseconds: 650);

  /// When to admit that start-up is taking a while.
  static const _slowAfter = Duration(milliseconds: 2500);

  late final AnimationController _reveal = AnimationController(
    duration: const Duration(milliseconds: 450),
    vsync: this,
  );

  /// Completes once the splash has been up for [_minimumShown].
  late final Future<void> _minimum = Future.delayed(_minimumShown);
  bool _slow = false;
  final _timers = <Timer>[];
  bool _left = false;

  @override
  void initState() {
    super.initState();
    _minimum; // Start the clock now, not when sign-in finishes.
    _timers
      ..add(Timer(const Duration(milliseconds: 120), _reveal.forward))
      ..add(Timer(_slowAfter, () => setState(() => _slow = true)));
    WidgetsBinding.instance.addPostFrameCallback((_) => _waitForAuth());
  }

  void _waitForAuth() {
    if (!mounted) return;
    final status = ref.read(authProvider).state.status;
    if (status != AuthStatus.initial) {
      _leave(status);
      return;
    }
    ref.listenManual(authProvider, (_, next) {
      if (next.state.status != AuthStatus.initial) _leave(next.state.status);
    });
  }

  Future<void> _leave(AuthStatus status) async {
    if (_left) return;
    _left = true;
    await _minimum;
    if (!mounted) return;
    context.go(
      status == AuthStatus.authenticated || status == AuthStatus.local
          ? '/home'
          : '/welcome',
    );
  }

  @override
  void dispose() {
    for (final t in _timers) {
      t.cancel();
    }
    _reveal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      // White status and navigation bar icons on the green.
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: AppColors.splash,
      ),
      child: Scaffold(
        backgroundColor: AppColors.splash,
        body: Stack(
          fit: StackFit.expand,
          children: [
            // Dead centre of the whole window, like the native screen.
            Center(
              child: Semantics(
                label: 'TrackIt',
                image: true,
                child: Image.asset(
                  'assets/splash_logo.png',
                  width: logoSize,
                  height: logoSize,
                  filterQuality: FilterQuality.medium,
                ),
              ),
            ),
            // The name below, without moving the mark.
            LayoutBuilder(
              builder: (context, box) => Padding(
                padding: EdgeInsets.only(
                  top: box.maxHeight / 2 + logoSize / 2,
                  left: 24,
                  right: 24,
                ),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: FadeTransition(
                    opacity: still
                        ? const AlwaysStoppedAnimation(1.0)
                        : CurvedAnimation(
                            parent: _reveal,
                            curve: Curves.easeOut,
                          ),
                    child: ExcludeSemantics(
                      child: Text(
                        'TrackIt',
                        style: AppTextStyles.h3.copyWith(
                          color: Colors.white,
                          fontSize: 20,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 24,
              right: 24,
              bottom: 40 + MediaQuery.paddingOf(context).bottom,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Only when start-up drags on.
                  AnimatedOpacity(
                    opacity: _slow ? 1 : 0,
                    duration: const Duration(milliseconds: 300),
                    child: Text(
                      'Getting things ready…',
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodySm.copyWith(color: Colors.white),
                    ),
                  ),
                  const SizedBox(height: 16),
                  FadeTransition(
                    opacity: still
                        ? const AlwaysStoppedAnimation(1.0)
                        : _reveal,
                    child: Text.rich(
                      const TextSpan(
                        children: [
                          TextSpan(text: 'Made with '),
                          WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Icon(
                              Icons.favorite_rounded,
                              size: 14,
                              color: Colors.white,
                            ),
                          ),
                          TextSpan(text: ' by Walker'),
                        ],
                      ),
                      semanticsLabel: 'Made with love by Walker',
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodySm.copyWith(color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
