import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/routes.dart';
import '../core/session.dart';

/// For a guest who opened sign-in or sign-up from inside the app (TASK-UI-5):
/// the phone's Back button returns to the app instead of closing it. The
/// guest session lives only in memory, so closing the app would lose it.
/// Someone who isn't in the app yet (first launch, signed out) is unaffected.
class GuestBack extends StatelessWidget {
  final Widget child;
  const GuestBack({super.key, required this.child});

  /// The height kept free for the Back button above the page's content.
  static const backHeight = 52.0;

  /// Back to where the guest came from; to Home when nothing is underneath.
  static void leave(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRoutes.appHome);
    }
  }

  /// Between sign-in and sign-up, keeping the way back when there is one.
  static void swap(BuildContext context, String route) {
    if (context.canPop()) {
      context.pushReplacement(route);
    } else {
      context.go(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!AppSessionScope.of(context).isGuest) return child;
    return PopScope(
      canPop: context.canPop(),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) context.go(AppRoutes.appHome);
      },
      // A visible Back too, in the top-left corner where it is looked for.
      // The page is told its safe area starts below the button, so a form
      // that has to scroll (a narrow phone, large text) never slides under it.
      child: Stack(
        children: [
          MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: MediaQuery.paddingOf(context) + const EdgeInsets.only(top: backHeight),
              viewPadding: MediaQuery.viewPaddingOf(context) + const EdgeInsets.only(top: backHeight),
            ),
            child: child,
          ),
          Positioned(
            top: MediaQuery.paddingOf(context).top + 4,
            // Clear of a camera cutout on the left when the phone is sideways.
            left: MediaQuery.paddingOf(context).left + 8,
            child: Material(
              type: MaterialType.transparency,
              child: TextButton.icon(
                onPressed: () => leave(context),
                icon: const Icon(Icons.arrow_back_rounded, size: 20),
                label: const Text('Back'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
