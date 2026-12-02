// TASK-UI-5 part 2, PR B: the nav bar, the every-screen pass, swipe feedback.
// Fictional data only; the network and GPS are faked.
import 'dart:async';

import 'package:cravera/core/routes.dart';
import 'package:cravera/core/session.dart';
import 'package:cravera/main.dart';
import 'package:cravera/models/place_details.dart';
import 'package:cravera/models/restaurant.dart';
import 'package:cravera/services/craving_search.dart';
import 'package:cravera/services/location_service.dart';
import 'package:cravera/widgets/floating_cards.dart';
import 'package:cravera/widgets/glass_nav.dart';
import 'package:cravera/widgets/swipe_decision.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'auth_test.dart' show FakeAuth;
import 'craving_search_test.dart' show FakePlaces;

const _nearby = SearchLocation(latitude: 10, longitude: 20, label: 'Near you', isDevice: true);

class _FoundLocation extends LocationService {
  const _FoundLocation();
  @override
  Future<LocationResult> current() async => const LocationResult.found(_nearby);
}

Restaurant _place(String id, String name) => Restaurant(
      placeId: id,
      name: name,
      cuisine: 'Ramen Restaurant',
      address: '$id Example St',
      latitude: 10.001,
      longitude: 20.001,
      distanceMeters: 150,
      priceLevel: 2,
    );

Future<void> _settle(WidgetTester tester) async {
  // The logo animates forever, so pumpAndSettle never finishes. Step time instead.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _settle(tester);
}

/// Scrolls the page's list until [finder] is built and on screen, then taps it.
Future<void> _scrollToAndTap(WidgetTester tester, Finder finder) async {
  await tester.dragUntilVisible(finder, find.byType(ListView).first, const Offset(0, -200));
  await _settle(tester);
  await _tapVisible(tester, finder);
}

/// The app with a guest on Home.
Future<AppSession> _guestHome(WidgetTester tester, [FakePlaces? places]) async {
  final session = AppSession(
    locationService: const _FoundLocation(),
    search: CravingSearch(places: places ?? FakePlaces((_) => [_place('a', 'Test Noodle House'), _place('b', 'Sample Ramen Bar')])),
  );
  await tester.pumpWidget(MyApp(session: session));
  await tester.pump();
  await tester.tap(find.text('Continue as guest'));
  await _settle(tester);
  return session;
}

Future<void> _searchFor(WidgetTester tester, String craving) async {
  await tester.enterText(find.byKey(const Key('craving-input')), craving);
  await tester.tap(find.byTooltip('Search'));
  await _settle(tester);
}

Finder _inNav(IconData icon) => find.descendant(of: find.byType(GlassNav), matching: find.byIcon(icon));

String _cravingText(WidgetTester tester) => tester
    .widget<EditableText>(find.descendant(of: find.byKey(const Key('craving-input')), matching: find.byType(EditableText)))
    .controller
    .text;

void main() {
  for (final scale in [1.0, 2.0]) {
    testWidgets('nav bar at ${scale}x text: the current tab is filled, the others outlined, and nothing clips', (tester) async {
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _guestHome(tester);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await _settle(tester);
      expect(_inNav(Icons.home_rounded), findsOneWidget);
      for (final idle in [Icons.bookmark_border_rounded, Icons.group_outlined, Icons.person_outline_rounded]) {
        expect(_inNav(idle), findsOneWidget);
      }
      expect(_inNav(Icons.bookmark_rounded), findsNothing);

      await tester.tap(find.descendant(of: find.byType(GlassNav), matching: find.text('Saved')));
      await _settle(tester);
      expect(_inNav(Icons.bookmark_rounded), findsOneWidget);
      expect(_inNav(Icons.home_outlined), findsOneWidget);
      expect(_inNav(Icons.home_rounded), findsNothing);
      expect(tester.takeException(), isNull, reason: 'no overflow');
    });
  }

  testWidgets('with the keyboard up, the nav bar is under it on Home and on the chat', (tester) async {
    addTearDown(tester.view.reset);
    await _guestHome(tester, FakePlaces((_) => []));
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    const keyboard = 300.0;
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard * tester.view.devicePixelRatio);
    await _settle(tester);
    Finder saved() => find.descendant(of: find.byType(GlassNav), matching: find.text('Saved'));
    expect(tester.getRect(saved()).top, greaterThanOrEqualTo(screen.height - keyboard), reason: 'Home');
    expect(tester.getRect(find.byKey(const Key('craving-input'))).bottom, lessThanOrEqualTo(screen.height - keyboard),
        reason: 'the field is above the keyboard');

    tester.view.viewInsets = FakeViewPadding.zero;
    await _settle(tester);
    await _searchFor(tester, 'qzxv');
    expect(find.text('New search'), findsOneWidget);
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard * tester.view.devicePixelRatio);
    await _settle(tester);
    expect(tester.getRect(saved()).top, greaterThanOrEqualTo(screen.height - keyboard), reason: 'the chat');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a guest who opens Create account gets back to their tab, by the Back button or the phone', (tester) async {
    final session = await _guestHome(tester);
    await tester.tap(find.descendant(of: find.byType(GlassNav), matching: find.text('Saved')));
    await _settle(tester);
    await tester.tap(find.text('Create account'));
    await _settle(tester);
    expect(find.text('Create your account'), findsOneWidget);

    await tester.tap(find.text('Back'));
    await _settle(tester);
    expect(find.text('Create an account to save places'), findsOneWidget, reason: 'back on Saved');

    // Through sign-up to sign-in, then the phone's Back button.
    await tester.tap(find.text('Create account'));
    await _settle(tester);
    await _scrollToAndTap(tester, find.text('Already have an account? Sign in'));
    expect(find.text('Don’t have an account? Sign up'), findsOneWidget, reason: 'on sign-in');
    expect(await tester.binding.handlePopRoute(), isTrue, reason: 'Back is handled: the app does not close');
    await _settle(tester);
    expect(find.text('Create an account to save places'), findsOneWidget, reason: 'back on Saved');
    expect(session.isGuest, isTrue, reason: 'the guest session is kept');
  });

  testWidgets('after "check your email", Go to sign in keeps the guest\'s way back to their tab', (tester) async {
    final session = AppSession(
      auth: FakeAuth(), // sign-up answers "confirm your email"
      locationService: const _FoundLocation(),
      search: CravingSearch(places: FakePlaces((_) => [])),
    );
    await tester.pumpWidget(MyApp(session: session));
    await tester.pump();
    await tester.tap(find.text('Continue as guest'));
    await _settle(tester);
    await tester.tap(find.descendant(of: find.byType(GlassNav), matching: find.text('Saved')));
    await _settle(tester);
    await tester.tap(find.text('Create account'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Test Person');
    await tester.enterText(find.widgetWithText(TextField, 'Email'), 'new-tester@example.test');
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'correct-horse-1');
    await _tapVisible(tester, find.widgetWithText(FilledButton, 'Create account'));
    await _tapVisible(tester, find.text('Go to sign in'));
    expect(find.text('Don’t have an account? Sign up'), findsOneWidget, reason: 'on sign-in');
    expect(await tester.binding.handlePopRoute(), isTrue);
    await _settle(tester);
    expect(find.text('Create an account to save places'), findsOneWidget, reason: 'back on Saved, not Home');
    expect(session.isGuest, isTrue);
  });

  testWidgets('on a narrow phone at 2x text the sign-up form scrolls below Back, never under it', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _guestHome(tester);
    await tester.tap(find.descendant(of: find.byType(GlassNav), matching: find.text('Saved')));
    await _settle(tester);
    await tester.tap(find.text('Create account'));
    await _settle(tester);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1136); // 320 x 568
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    final back = tester.getRect(find.text('Back'));
    final form = find.byType(ListView).first;
    expect(tester.getRect(form).top, greaterThanOrEqualTo(back.bottom), reason: 'the form starts below Back');
    await tester.drag(form, const Offset(0, -400));
    await _settle(tester);
    expect(tester.state<ScrollableState>(find.descendant(of: form, matching: find.byType(Scrollable)).first).position.pixels,
        greaterThan(100), reason: 'the test needs a form that scrolls');
    expect(tester.getRect(form).top, greaterThanOrEqualTo(back.bottom), reason: 'scrolled, it still ends below Back');
    await tester.tap(find.text('Back'));
    await _settle(tester);
    expect(find.text('Create an account to save places'), findsOneWidget);
  });

  testWidgets('on a sideways phone with a camera cutout on the left, Back is clear of it and still works', (tester) async {
    addTearDown(tester.view.reset);
    await _guestHome(tester);
    await tester.tap(find.descendant(of: find.byType(GlassNav), matching: find.text('Saved')));
    await _settle(tester);
    await tester.tap(find.text('Create account'));
    await _settle(tester);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640); // 568 x 320, sideways
    tester.view.padding = const FakeViewPadding(left: 96, top: 48); // a 48 dp cutout, a 24 dp status bar
    tester.view.viewPadding = const FakeViewPadding(left: 96, top: 48);
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    final back = tester.getRect(find.widgetWithText(TextButton, 'Back'));
    expect(back.left, greaterThanOrEqualTo(48), reason: 'right of the cutout');
    expect(back.top, greaterThanOrEqualTo(24), reason: 'below the status bar');
    await tester.tap(find.text('Back'));
    await _settle(tester);
    expect(find.text('Create an account to save places'), findsOneWidget);
  });

  testWidgets('a guest on sign-in with nothing underneath goes Home on Back, never out of the app', (tester) async {
    final session = await _guestHome(tester);
    GoRouter.of(tester.element(find.byType(GlassNav))).go(AppRoutes.signIn);
    await _settle(tester);
    expect(find.text('Don’t have an account? Sign up'), findsOneWidget);
    expect(find.text('Back'), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue, reason: 'Back is handled: the app does not close');
    await _settle(tester);
    expect(find.text('What are you craving?'), findsOneWidget);
    expect(session.isGuest, isTrue);
  });

  testWidgets("before anyone is in the app, sign-in has no Back, and the phone's Back opens nothing", (tester) async {
    final session = AppSession(locationService: const _FoundLocation(), search: CravingSearch(places: FakePlaces((_) => [])));
    await tester.pumpWidget(MyApp(session: session));
    await tester.pump();
    expect(find.text('Continue as guest'), findsOneWidget);
    expect(find.text('Back'), findsNothing);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byType(GlassNav), findsNothing, reason: 'still outside the app');
    expect(session.canEnterApp, isFalse);
  });

  /// A guest, in an app that has accounts, on the sign-in form opened from Profile.
  Future<AppSession> guestOnSignIn(WidgetTester tester, {String? search}) async {
    final session = AppSession(
      auth: FakeAuth(),
      locationService: const _FoundLocation(),
      search: CravingSearch(places: FakePlaces((q) => q == 'ramen' ? [_place('a', 'Test Noodle House')] : [])),
    );
    await tester.pumpWidget(MyApp(session: session));
    await tester.pump();
    await tester.tap(find.text('Continue as guest'));
    await _settle(tester);
    if (search != null) {
      await _searchFor(tester, search);
    } else {
      await tester.enterText(find.byKey(const Key('craving-input')), 'a guest draft');
    }
    await tester.tap(find.descendant(of: find.byType(GlassNav), matching: find.text('Profile')));
    await _settle(tester);
    await _scrollToAndTap(tester, find.text('Sign in'));
    expect(find.text('Don’t have an account? Sign up'), findsOneWidget, reason: 'on sign-in');
    return session;
  }

  Future<void> submitSignIn(WidgetTester tester, String password) async {
    await tester.enterText(find.widgetWithText(TextField, 'Email'), FakeAuth.knownEmail);
    await tester.enterText(find.widgetWithText(TextField, 'Password'), password);
    await _tapVisible(tester, find.widgetWithText(FilledButton, 'Sign in'));
  }

  testWidgets('a guest who signs in keeps where they were searching and the search they left open (maintainer, 2026-11-29)', (tester) async {
    // Intended: the guest session lives only in the running app, so whoever
    // holds the phone could already see this; nothing of it is sent to the account.
    final session = await guestOnSignIn(tester, search: 'qzxv');
    final placeBefore = session.searchLocation;
    await submitSignIn(tester, FakeAuth.knownPassword);
    expect(session.isSignedIn, isTrue);
    expect(session.searchLocation, placeBefore);
    expect(session.search.status, SearchStatus.exhausted);
    expect(find.text('New search'), findsOneWidget, reason: 'the search the guest left open is still there');
  });

  testWidgets('a wrong password on the sign-in a guest opened grants nothing: still a guest, with the way back', (tester) async {
    final session = await guestOnSignIn(tester);
    await submitSignIn(tester, 'wrong-password-1');
    expect(find.text('That email and password don’t match.'), findsOneWidget);
    expect(session.isSignedIn, isFalse);
    expect(session.isGuest, isTrue);
    await tester.tap(find.text('Back'));
    await _settle(tester);
    expect(find.text('Sign in'), findsOneWidget, reason: 'back on the guest Profile');
    expect(find.text('Sign out'), findsNothing);
  });

  testWidgets("a guest who signs in from that form is in their account: the guest's draft is gone and Back leads to no sign-in", (tester) async {
    final session = await guestOnSignIn(tester);
    await submitSignIn(tester, FakeAuth.knownPassword);
    expect(session.isSignedIn, isTrue);
    expect(session.isGuest, isFalse);
    expect(find.text('What are you craving?'), findsOneWidget, reason: 'on Home');
    expect(_cravingText(tester), isEmpty, reason: 'what the guest typed is not carried into the account');
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('Don’t have an account? Sign up'), findsNothing, reason: 'the sign-in form is not underneath');
    expect(find.text('Back'), findsNothing);
  });

  testWidgets('a guest on Profile is offered Sign in, not Sign out, and can come back', (tester) async {
    final session = await _guestHome(tester);
    await tester.tap(find.descendant(of: find.byType(GlassNav), matching: find.text('Profile')));
    await _settle(tester);
    expect(find.text('Sign out'), findsNothing);
    await _scrollToAndTap(tester, find.text('Sign in'));
    expect(find.text('Don’t have an account? Sign up'), findsOneWidget, reason: 'on sign-in');
    await tester.tap(find.text('Back'));
    await _settle(tester);
    // Profile again, where it was left (scrolled to its last row).
    expect(find.text('Don’t have an account? Sign up'), findsNothing);
    expect(find.text('Sign in'), findsOneWidget, reason: 'back on Profile');
    expect(find.descendant(of: find.byType(GlassNav), matching: find.byIcon(Icons.person_rounded)), findsOneWidget);
    expect(session.isGuest, isTrue);
  });

  testWidgets('a new craving starts with an empty field, from the card and from the chat', (tester) async {
    await _guestHome(tester, FakePlaces((q) => q == 'ramen' ? [_place('a', 'Test Noodle House')] : []));
    await _searchFor(tester, 'ramen');
    expect(find.text('Test Noodle House'), findsOneWidget);
    await _tapVisible(tester, find.byTooltip('New craving'));
    expect(find.text('What are you craving?'), findsOneWidget);
    expect(_cravingText(tester), isEmpty, reason: 'after New craving');

    await _searchFor(tester, 'qzxv');
    await tester.tap(find.text('New search'));
    await _settle(tester);
    expect(_cravingText(tester), isEmpty, reason: 'after New search');
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('"New craving" and the bookmark are in a toolbar above the card, never over it, however it is scrolled (${scale}x text)', (tester) async {
      const people = 'People in this fictional summary like the broth, the noodles, the eggs, the service, the room, '
          'the music, the prices and the short wait, and they say so at a length that fills a small phone more than once, '
          'so that everything above it on the card can be scrolled out of view.';
      final places = FakePlaces(
        (_) => [
          const Restaurant(
            placeId: 'a',
            name: 'Test Noodle House',
            photoName: 'places/a/photos/p',
            photoAuthors: [PhotoAuthor(name: 'Test Photographer', uri: 'https://maps.google.com/maps/contrib/fake')],
            latitude: 10.001,
            longitude: 20.001,
          ),
        ],
        photo: (_) => Uint8List.fromList([1, 2, 3]),
      )..detailsAnswer = (_) => const PlaceDetails(
              placeId: 'a',
              editorialSummary: 'A fictional noodle shop.',
              reviewSummary: '$people $people $people',
              reviewSummaryDisclosure: 'Summarized with Gemini',
            );
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _guestHome(tester, places);
      await _searchFor(tester, 'ramen');
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(640, 1136); // 320 x 568
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow');

      final card = find.descendant(of: find.byType(SwipeDecision), matching: find.byType(Scrollable)).first;
      final toolbar = find.byKey(const Key('card-toolbar'));
      final controls = [find.byTooltip('New craving'), find.byTooltip('Bookmark')];
      void expectToolbarAboveCard(String when) {
        final bar = tester.getRect(toolbar);
        expect(bar.bottom, lessThanOrEqualTo(tester.getRect(card).top), reason: '$when: the card starts where the toolbar ends');
        for (final control in controls) {
          expect(control.hitTestable(), findsOneWidget, reason: when);
          expect(bar.expandToInclude(tester.getRect(control)), bar, reason: '$when: inside the toolbar');
        }
      }

      expectToolbarAboveCard('at the top');
      final barAtTop = tester.getRect(toolbar);

      // Scrolled to the end: the toolbar has not moved, and the photo's
      // credit link has gone out of the top of the card.
      final position = tester.state<ScrollableState>(card).position;
      position.jumpTo(position.maxScrollExtent);
      await _settle(tester);
      expect(position.pixels, greaterThan(100), reason: 'the card is scrolled');
      expectToolbarAboveCard('scrolled');
      expect(tester.getRect(toolbar), barAtTop);
      final credit = find.text('Photo: Test Photographer');
      expect(tester.getRect(credit).bottom, lessThanOrEqualTo(tester.getRect(card).top), reason: 'scrolled out of view');

      // With a keyboard: Shift+Tab walks back up the page to the credit
      // link, which comes back into view below the toolbar, not behind it.
      final creditFocus = Focus.of(tester.element(credit));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      for (var i = 0; i < 12 && FocusManager.instance.primaryFocus != creditFocus; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await _settle(tester);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(FocusManager.instance.primaryFocus, creditFocus, reason: 'Shift+Tab reached the link');
      final shown = tester.getRect(credit);
      expect(shown.top, greaterThanOrEqualTo(tester.getRect(toolbar).bottom), reason: 'the focused link is below the toolbar');
      expect(tester.getRect(card).expandToInclude(shown), tester.getRect(card), reason: 'and whole, inside the card');
      expect(credit.hitTestable(), findsOneWidget);

      // Turned sideways there is no room to keep a toolbar fixed: it becomes
      // the card's first row, the card keeps all the room above the footer,
      // and where the guest had scrolled to is kept.
      tester.view.physicalSize = const Size(1136, 640); // 568 x 320
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(find.descendant(of: card, matching: toolbar), findsOneWidget, reason: 'the toolbar is part of the card');
      expect(tester.state<ScrollableState>(card).position, same(position), reason: 'the same card, not a new one');
      expect(position.pixels, greaterThan(0), reason: 'still scrolled');
      expect(tester.getRect(card).top, 0, reason: 'the card starts at the top of the window');
      expect(tester.getRect(card).height, greaterThanOrEqualTo(80), reason: 'the card keeps room to be read and swiped');
      position.jumpTo(0);
      await _settle(tester);
      for (final control in controls) {
        expect(control.hitTestable(), findsOneWidget, reason: 'at the top of the card');
      }
      tester.view.physicalSize = const Size(640, 1136);
      await _settle(tester);
      expectToolbarAboveCard('upright again');

      await tester.tap(find.byTooltip('New craving'));
      await _settle(tester);
      expect(find.text('What are you craving?'), findsOneWidget);
    });
  }

  testWidgets('at large text the drifting cards are not drawn behind Home or behind the loading view', (tester) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final gate = Completer<List<Restaurant>>();
    await _guestHome(tester, FakePlaces((_) => gate.future));
    expect(find.byType(FloatingCards), findsOneWidget);
    await _searchFor(tester, 'ramen');
    expect(find.text('Understanding your craving'), findsOneWidget, reason: 'the search is still loading');
    expect(find.byType(FloatingCards), findsOneWidget, reason: 'at 1x they drift behind the loading view');

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await _settle(tester);
    expect(find.byType(FloatingCards), findsNothing, reason: 'loading view at 2x');
    gate.complete([]);
    await _settle(tester);
    await tester.tap(find.text('New search'));
    await _settle(tester);
    expect(find.text('What are you craving?'), findsOneWidget);
    expect(find.byType(FloatingCards), findsNothing, reason: 'Home at 2x');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a swipe in progress shows which way it goes, and fills in once letting go will decide', (tester) async {
    final places = FakePlaces((_) => [_place('a', 'Test Noodle House'), _place('b', 'Sample Ramen Bar')]);
    await _guestHome(tester, places);
    await _searchFor(tester, 'ramen');
    Finder inBadge(String key, Finder what) => find.descendant(of: find.byKey(Key(key)), matching: what);

    final finger = await tester.startGesture(tester.getCenter(find.text('Test Noodle House')));
    await finger.moveBy(const Offset(40, 0));
    await finger.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(inBadge('swipe-badge', find.text("Let's go")), findsOneWidget, reason: 'going right, not far enough yet');
    expect(inBadge('swipe-badge', find.byIcon(Icons.navigation_rounded)), findsOneWidget);
    expect(find.byKey(const Key('swipe-badge-armed')), findsNothing);

    await finger.moveBy(const Offset(300, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(inBadge('swipe-badge-armed', find.text("Let's go")), findsOneWidget, reason: 'far enough: letting go decides');

    // Dragged much further without letting go: the card stops short, so the
    // badge that says what letting go will do stays on screen.
    await finger.moveBy(const Offset(600, 0));
    await tester.pump(const Duration(milliseconds: 200));
    final card = tester.getRect(find.byType(SwipeDecision));
    final badge = tester.getRect(find.byKey(const Key('swipe-badge-armed')));
    expect(badge.left, greaterThanOrEqualTo(card.left), reason: 'the whole badge is inside the card area');
    expect(badge.right, lessThanOrEqualTo(card.right), reason: 'the whole badge is inside the card area');
    await finger.moveBy(const Offset(-600, 0)); // back to where the next step expects it
    await tester.pump();

    await finger.moveBy(const Offset(-760, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(inBadge('swipe-badge-armed', find.text('Not this')), findsOneWidget, reason: 'the other way');
    expect(inBadge('swipe-badge-armed', find.byIcon(Icons.close_rounded)), findsOneWidget);

    // Back short of the middle and let go: nothing is decided, and while the
    // card springs back (it overshoots the middle) no badge shows at all,
    // least of all the opposite one.
    await finger.moveBy(const Offset(300, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('swipe-badge-armed')), findsNothing, reason: 'no longer far enough');
    expect(inBadge('swipe-badge', find.text('Not this')), findsOneWidget, reason: 'still left of the middle');
    await finger.up();
    for (var i = 0; i < 11; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text("Let's go"), findsOneWidget, reason: 'only the button: no badge during the spring back (frame $i)');
      expect(find.byKey(const Key('swipe-badge')), findsNothing, reason: 'frame $i');
    }
    await _settle(tester);
    expect(find.byKey(const Key('swipe-badge')), findsNothing);
    expect(find.byKey(const Key('swipe-badge-armed')), findsNothing);
    expect(find.text('Test Noodle House'), findsOneWidget, reason: 'a swipe brought back decides nothing');
    expect(places.queries, ['ramen']);
  });

  for (final (right, size, shape) in [
    (true, const Size(640, 1136), 'narrow'), // 320 x 568
    (false, const Size(640, 1136), 'narrow'),
    (true, const Size(1136, 640), 'short sideways'), // 568 x 320: little height above the buttons
    (false, const Size(1136, 640), 'short sideways'),
  ]) {
    testWidgets('on a $shape phone at 2x text a long swipe ${right ? 'right' : 'left'} keeps the whole badge on screen', (tester) async {
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _guestHome(tester);
      await _searchFor(tester, 'ramen');
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await _settle(tester);
      final finger = await tester.startGesture(tester.getCenter(find.byType(SwipeDecision)));
      final way = right ? 1.0 : -1.0;
      await finger.moveBy(Offset(20 * way, 0));
      await finger.moveBy(Offset(290 * way, 0)); // nearly the whole width, finger still down
      await tester.pump(const Duration(milliseconds: 200));
      final view = tester.getRect(find.byType(SwipeDecision));
      // Armed, the badge is drawn at exactly the size it is laid out at.
      final badge = tester.getRect(find.byKey(const Key('swipe-badge-armed')));
      expect(badge.left, greaterThanOrEqualTo(view.left), reason: 'not cut on the left');
      expect(badge.right, lessThanOrEqualTo(view.right), reason: 'not cut on the right');
      expect(badge.top, greaterThanOrEqualTo(view.top), reason: 'not cut at the top');
      expect(badge.bottom, lessThanOrEqualTo(view.bottom), reason: 'not cut at the bottom');
      expect(badge.height, greaterThan(40), reason: 'still large enough to read');
      expect(find.descendant(of: find.byKey(const Key('swipe-badge-armed')), matching: find.text(right ? "Let's go" : 'Not this')),
          findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      // Let go: the decision is made, and what follows fits this screen too.
      await finger.up();
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow after deciding');
      expect(right ? find.text('Navigate there') : find.text('Sample Ramen Bar'), findsOneWidget);
      if (right) {
        expect(find.text('Cancel').hitTestable(), findsOneWidget, reason: 'the whole directions sheet is reachable');
      }
    });
  }

  testWidgets('on a short window at large text the directions sheet fills it but stays below the status bar, and scrolls', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _guestHome(tester);
    await _searchFor(tester, 'ramen');
    await _tapVisible(tester, find.text("Let's go"));
    expect(find.text('Navigate there'), findsOneWidget);
    // The window becomes short, with a status bar, at very large text: the
    // sheet's rows no longer fit and it grows to the top of what it may use.
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640); // 568 x 320, sideways
    tester.view.padding = const FakeViewPadding(top: 80); // 40 dp
    tester.view.viewPadding = const FakeViewPadding(top: 80);
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    await _settle(tester);
    tester.takeException(); // the card behind the sheet is not this test's subject
    final sheet = tester.getRect(find.ancestor(of: find.text('Navigate there'), matching: find.byType(SingleChildScrollView)).first);
    expect(sheet.height, greaterThan(250), reason: 'the test needs a sheet that fills the window');
    expect(sheet.top, greaterThanOrEqualTo(40), reason: 'clear of the status bar');
    expect(tester.getRect(find.text('Navigate there')).top, greaterThanOrEqualTo(40));
    await tester.ensureVisible(find.text('Cancel'));
    await _settle(tester);
    expect(find.text('Cancel').hitTestable(), findsOneWidget, reason: 'the last row can be scrolled to');
  });

  testWidgets('a fast, short swipe decides nothing: the badge was not filled, so letting go springs back', (tester) async {
    final places = FakePlaces((_) => [_place('a', 'Test Noodle House'), _place('b', 'Sample Ramen Bar')]);
    await _guestHome(tester, places);
    await _searchFor(tester, 'ramen');
    // 120 of 800 wide (the rule is 224), thrown at well over the old flick speed.
    await tester.fling(find.text('Test Noodle House'), const Offset(-120, 0), 3000);
    await _settle(tester);
    expect(find.text('Test Noodle House'), findsOneWidget, reason: 'not rejected');
    expect(find.text('Navigate there'), findsNothing);

    // The badge is fully opaque from the start of a drag.
    final finger = await tester.startGesture(tester.getCenter(find.text('Test Noodle House')));
    await finger.moveBy(const Offset(30, 0));
    await finger.moveBy(const Offset(30, 0));
    await tester.pump();
    final badge = find.byKey(const Key('swipe-badge'));
    expect(badge, findsOneWidget);
    expect(find.ancestor(of: badge, matching: find.byType(Opacity)).evaluate().where((e) => (e.widget as Opacity).opacity < 1), isEmpty,
        reason: 'nothing fades the label');
    await finger.moveBy(const Offset(-60, 0));
    await finger.up();
    await _settle(tester);
  });

  testWidgets('a card caught on its way back starts again: two short swipes never add up to a decision', (tester) async {
    await _guestHome(tester);
    await _searchFor(tester, 'ramen');
    final from = tester.getCenter(find.text('Test Noodle House'));
    for (final way in [1.0, -1.0]) {
      // 200 of 800 wide (the rule is 224): let go, and the card springs back.
      final first = await tester.startGesture(from);
      await first.moveBy(Offset(20 * way, 0));
      await first.moveBy(Offset(180 * way, 0));
      await first.up();
      await tester.pump(const Duration(milliseconds: 40)); // still on its way back
      // Caught at once and dragged 100 more: 300 in all, but only 100 this time.
      final second = await tester.startGesture(from);
      await second.moveBy(Offset(20 * way, 0));
      await second.moveBy(Offset(80 * way, 0));
      await tester.pump();
      expect(find.byKey(const Key('swipe-badge')), findsOneWidget, reason: 'the badge is not filled in');
      expect(find.byKey(const Key('swipe-badge-armed')), findsNothing);
      await second.up();
      await _settle(tester);
      expect(find.text('Test Noodle House'), findsOneWidget, reason: 'not rejected');
      expect(find.text('Navigate there'), findsNothing, reason: 'directions did not open');
    }
  });

  testWidgets('a long drag that comes part of the way back still decides by where the finger is', (tester) async {
    addTearDown(tester.view.reset);
    await _guestHome(tester);
    await _searchFor(tester, 'ramen');
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1136); // 320 wide: letting go decides from 89.6
    await _settle(tester);
    final finger = await tester.startGesture(tester.getCenter(find.byType(SwipeDecision)));
    await finger.moveBy(const Offset(20, 0)); // the drag starts
    await finger.moveBy(const Offset(280, 0)); // far right: the card is drawn at its limit (160)
    await finger.moveBy(const Offset(-150, 0)); // part of the way back: the finger is still 130 to 150 right
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('swipe-badge-armed')), findsOneWidget, reason: 'still far enough, and the badge says so');
    await finger.up();
    await _settle(tester);
    expect(find.text('Navigate there'), findsOneWidget, reason: "Let's go was decided");
  });

  testWidgets('the card shows Google\'s summaries whole, never cut with "…"', (tester) async {
    const about = 'A fictional noodle shop with a long description that goes on about broth, noodles, toppings, '
        'the room, the music and the neighbours, written only to be longer than three lines on a phone.';
    const people = 'People in this fictional summary like the broth, the noodles, the eggs, the service, the room, '
        'the music, the prices and the short wait, and they say so at a length that needs more than three lines.';
    final places = FakePlaces((_) => [_place('a', 'Test Noodle House')])
      ..detailsAnswer = (_) => const PlaceDetails(
            placeId: 'a',
            editorialSummary: about,
            reviewSummary: people,
            reviewSummaryDisclosure: 'Summarized with Gemini',
          );
    addTearDown(tester.view.reset);
    await _guestHome(tester, places);
    await _searchFor(tester, 'ramen');
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1136); // 320 x 568
    await _settle(tester);
    for (final whole in [about, people]) {
      final shown = tester.widget<Text>(find.text(whole));
      expect(shown.maxLines, isNull, reason: 'no line limit');
      expect(shown.overflow, isNull, reason: 'no "…"');
    }
    expect(tester.takeException(), isNull, reason: 'no overflow');
  });
}
