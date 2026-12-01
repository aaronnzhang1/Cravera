import 'dart:async';
import 'dart:typed_data';

import 'package:cravera/core/session.dart';
import 'package:cravera/main.dart';
import 'package:cravera/models/place_details.dart';
import 'package:cravera/models/restaurant.dart';
import 'package:cravera/screens/home_screen.dart';
import 'package:cravera/services/craving_search.dart';
import 'package:cravera/services/location_service.dart';
import 'package:cravera/services/places_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';

import 'craving_search_test.dart' show FakePlaces;

// Fictional data only; the network and GPS are faked.

const _nearby = SearchLocation(latitude: 10, longitude: 20, label: 'Near you', isDevice: true);

class _FoundLocation extends LocationService {
  const _FoundLocation();
  @override
  Future<LocationResult> current() async => const LocationResult.found(_nearby);
}

Restaurant _place(String id, String name, {int? priceLevel = 2}) => Restaurant(
      placeId: id,
      name: name,
      cuisine: 'Ramen Restaurant',
      address: '$id Example St',
      latitude: 10.001,
      longitude: 20.001,
      distanceMeters: 150,
      priceLevel: priceLevel,
    );

Future<void> _settle(WidgetTester tester) async {
  // The logo animates forever, so pumpAndSettle never finishes. Step time instead.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<AppSession> _homeWith(WidgetTester tester, FakePlaces places) async {
  final session = AppSession(locationService: const _FoundLocation(), search: CravingSearch(places: places));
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

void main() {
  testWidgets('the card says the distance is from you, or from the place the search used (TASK-007)', (tester) async {
    final places = FakePlaces((q) => [_place('a', 'Test Noodle House')]);
    final session = await _homeWith(tester, places);

    await _searchFor(tester, 'ramen');
    expect(find.textContaining(RegExp(r'^\d+\.\d (mi|km) from you$')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^\d+\.\d (miles|kilometres) from you$')), findsOneWidget);

    // A new place drops the current search, back to Home.
    session.useFoundPlace(const SearchLocation(latitude: 11, longitude: 21, label: 'Example Square'));
    await _settle(tester);
    await _searchFor(tester, 'ramen');
    expect(places.locations.last.label, 'Example Square');
    expect(find.textContaining(RegExp(r'^\d+\.\d (mi|km) from Example Square$')), findsOneWidget);
    expect(find.textContaining('from you'), findsNothing);

    // A picked place that happens to be called "Near you" is still a place,
    // not the device: the card names it (Codex round 1 on #62).
    session.useFoundPlace(const SearchLocation(latitude: 12, longitude: 22, label: 'Near you', matchedByGoogle: true));
    await _settle(tester);
    await _searchFor(tester, 'ramen');
    expect(find.textContaining(RegExp(r'^\d+\.\d (mi|km) from Near you · Google Maps$')), findsOneWidget);
    expect(find.textContaining(RegExp(r'from you$')), findsNothing);
  });

  testWidgets('a craving shows a real result; No walks the results, then asks to refine', (tester) async {
    final places = FakePlaces((q) => q == 'ramen'
        ? [_place('a', 'Test Noodle House'), _place('b', 'Sample Ramen Bar')]
        : [_place('c', 'Example Spicy Ramen')]);
    await _homeWith(tester, places);

    await _searchFor(tester, 'ramen');
    expect(find.text('Test Noodle House'), findsOneWidget);
    expect(places.locations.single.label, 'Near you', reason: 'searches around the device location');

    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    expect(find.text('Sample Ramen Bar'), findsOneWidget);

    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    expect(find.text('No more results from this search.'), findsOneWidget);
    expect(places.queries, ['ramen'], reason: 'No never makes a new request');

    await tester.enterText(find.widgetWithText(TextField, 'Tell me more…'), 'spicy');
    await tester.tap(find.byTooltip('Search again'));
    await _settle(tester);
    expect(places.queries, ['ramen', 'ramen spicy']);
    expect(find.text('Example Spicy Ramen'), findsOneWidget);
  });

  testWidgets('while searching, Cravera shows what it understood, before any place', (tester) async {
    final gate = Completer<List<Restaurant>>();
    final places = FakePlaces((_) => gate.future)
      ..understandAnswer = (_) => const UnderstandAnswer(
            intent: {'textQuery': 'cozy ramen', 'includedType': 'ramen_restaurant', 'priceLevels': [1, 2], 'distance': 'near', 'wants': ['cozy'], 'avoids': []},
            understood: true,
          );
    await _homeWith(tester, places);
    await _searchFor(tester, 'cozy ramen');
    for (final label in ['ramen', 'cozy', r'$–$$', 'nearby']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.bySemanticsLabel(RegExp('Cravera understood: ramen')), findsOneWidget);
    expect(find.text('Test Noodle House'), findsNothing, reason: 'no place facts before Places answers');
    gate.complete([_place('a', 'Test Noodle House')]);
    await _settle(tester);
    expect(find.text('Test Noodle House'), findsOneWidget);
    expect(find.text('nearby'), findsNothing);
  });

  testWidgets("the card shows what the guest needed and Google's answer for each, only when there are some (TASK-012)", (tester) async {
    final checked = Restaurant(
      placeId: 'm',
      name: 'Test Patio Thai',
      latitude: 10.001,
      longitude: 20.001,
      checkedNeeds: const [
        CheckedNeed(text: 'Outdoor seating: yes, per Google', state: NeedState.yes),
        CheckedNeed(text: "Takeout: Google doesn't say", state: NeedState.unknown),
        CheckedNeed(text: 'Wine: no, per Google', state: NeedState.no),
      ],
    );
    // The details answer repeats the patio answer (already a chip) and adds one the search didn't check.
    final places = FakePlaces((_) => [checked, _place('b', 'Sample Ramen Bar')])
      ..detailsAnswer = (id) => PlaceDetails(
            placeId: id,
            take: 'A fictional place.',
            takeWhatItIs: 'A fictional place.',
            takePerGoogle: id == 'm' ? const ['Outdoor seating: yes, per Google', 'Delivery: no, per Google'] : const [],
            // "Why this pick" facts for the same Google fields as the needs, and one that isn't a need.
            why: id == 'm' ? const ['Outdoor seating', 'Serves wine', 'Rated 4.6 on Google'] : const [],
          );
    await _homeWith(tester, places);
    await _searchFor(tester, 'thai with a patio');
    expect(find.text('Outdoor seating: yes, per Google'), findsOneWidget);
    expect(find.text("Takeout: Google doesn't say"), findsOneWidget);
    expect(find.text('Wine: no, per Google'), findsOneWidget);
    // An answer already on the card as a chip is not said again in the take; one that isn't, is
    // (adversarial round 1 on #64: the take must not drop an answer the card doesn't show).
    expect(find.text('Outdoor seating: yes, per Google'), findsOneWidget);
    expect(find.textContaining('Delivery: no, per Google.'), findsOneWidget);
    // A fact a "yes" chip already says isn't repeated as a "why this pick" chip; one whose need is a "no", and
    // one that is no need at all, still show (seen live on #64: takeout said three times on one card).
    expect(find.text('Outdoor seating'), findsNothing);
    expect(find.text('Serves wine'), findsOneWidget);
    expect(find.text('Rated 4.6 on Google'), findsOneWidget);
    // Each answer has its own icon, so it never rests on colour alone.
    expect(find.byIcon(Icons.verified_rounded), findsOneWidget);
    expect(find.byIcon(Icons.help_outline_rounded), findsOneWidget);
    expect(find.byIcon(Icons.cancel_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    expect(find.text('Sample Ramen Bar'), findsOneWidget);
    expect(find.textContaining('per Google'), findsNothing, reason: 'a place with no checked need shows none');
    expect(find.textContaining("Google doesn't say"), findsNothing);
  });

  testWidgets('the card shows the server reasons for the pick, only when there are some', (tester) async {
    final matched = Restaurant(
      placeId: 'm',
      name: 'Test Bowl Bar',
      latitude: 10.001,
      longitude: 20.001,
      reasons: const ['In your price range', 'Close by'],
    );
    await _homeWith(tester, FakePlaces((_) => [matched, _place('b', 'Sample Ramen Bar')]));
    await _searchFor(tester, 'gym food');
    expect(find.text('In your price range'), findsOneWidget);
    expect(find.text('Close by'), findsOneWidget);

    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    expect(find.textContaining('price range'), findsNothing);
  });

  testWidgets('"Narrow it down" waits for the 5th No, stays small, and can be closed or hidden', (tester) async {
    await _homeWith(tester, FakePlaces((_) => [for (var i = 0; i < 8; i++) _place('$i', 'Test Place $i')]));
    await _searchFor(tester, 'ramen');
    for (var i = 0; i < CravingSearch.offerRefineAfter - 1; i++) {
      await _tapVisible(tester, find.text('Not this'));
      await _settle(tester);
    }
    expect(find.text('Narrow it down'), findsNothing, reason: 'not before the 5th No');
    expect(find.textContaining('Want to narrow'), findsNothing);

    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    expect(find.text('Narrow it down'), findsOneWidget);
    expect(find.byType(TextField).hitTestable(), findsNothing, reason: 'no input until asked');

    await _tapVisible(tester, find.text('Narrow it down'));
    await _settle(tester);
    expect(find.widgetWithText(TextField, 'e.g. cheaper, no seafood'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'e.g. cheaper, no seafood'), 'no seafood');
    await _tapVisible(tester, find.byTooltip('Close'));
    await _settle(tester);
    expect(find.widgetWithText(TextField, 'e.g. cheaper, no seafood'), findsNothing);
    expect(find.text('Narrow it down'), findsOneWidget);

    await _tapVisible(tester, find.byTooltip('Hide'));
    await _settle(tester);
    expect(find.text('Narrow it down'), findsNothing);
    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    expect(find.text('Narrow it down'), findsNothing, reason: 'stays hidden for this search');

    // A new search with the same words is a new search: the chip can come back,
    // without a draft typed for the old one.
    await _tapVisible(tester, find.text('New craving'));
    await _settle(tester);
    await _searchFor(tester, 'ramen');
    for (var i = 0; i < CravingSearch.offerRefineAfter; i++) {
      await _tapVisible(tester, find.text('Not this'));
      await _settle(tester);
    }
    expect(find.text('Narrow it down'), findsOneWidget);
    await _tapVisible(tester, find.text('Narrow it down'));
    await _settle(tester);
    expect(find.text('no seafood'), findsNothing, reason: 'the old draft is gone');
  });

  testWidgets('refine chips are always on the pick and refine with the current intent', (tester) async {
    final places = FakePlaces((_) => [_place('a', 'Test Noodle House'), _place('b', 'Sample Ramen Bar')])
      ..intent = {'textQuery': 'ramen'};
    await _homeWith(tester, places);
    await _searchFor(tester, 'ramen');

    for (final label in ['Cheaper', 'Closer', 'Something else']) {
      expect(find.widgetWithText(ActionChip, label), findsOneWidget, reason: 'visible before any No');
    }
    await _tapVisible(tester, find.widgetWithText(ActionChip, 'Cheaper'));
    await _settle(tester);
    expect(places.queries, ['ramen', 'cheaper']);
    expect(places.previousIntents.last, {'textQuery': 'ramen'});
  });

  testWidgets('a place without a price has no Cheaper chip: there is nothing to compare (TASK-006)', (tester) async {
    await _homeWith(tester, FakePlaces((_) => [_place('a', 'Test Noodle House', priceLevel: null)]));
    await _searchFor(tester, 'ramen');
    expect(find.widgetWithText(ActionChip, 'Cheaper'), findsNothing);
    expect(find.widgetWithText(ActionChip, 'Closer'), findsOneWidget);
  });

  testWidgets('on a short phone with a home indicator, chips and No / Yes are on screen without scrolling', (tester) async {
    addTearDown(tester.view.reset);
    await _homeWith(tester, FakePlaces((_) => [_place('a', 'A Test Place With A Name Long Enough To Wrap Twice')]));
    await _searchFor(tester, 'ramen');
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1136); // 320 x 568
    tester.view.padding = const FakeViewPadding(bottom: 68); // 34 pt home indicator
    await _settle(tester);

    expect(tester.takeException(), isNull, reason: 'no overflow');
    for (final label in ['Cheaper', 'Closer', 'Not this', "Let's go"]) {
      expect(find.text(label).hitTestable(), findsOneWidget, reason: '$label reachable without scrolling');
    }
    final yesBottom = tester.getBottomLeft(find.text("Let's go")).dy;
    expect(yesBottom, lessThanOrEqualTo(568 - 34), reason: 'above the home indicator');
    expect(tester.getSize(find.text('Not this')).height, tester.getSize(find.text("Let's go")).height,
        reason: 'neither label wraps on a small phone');
  });

  testWidgets('"Narrow it down" fits with the keyboard open on a short sideways phone', (tester) async {
    addTearDown(tester.view.reset);
    await _homeWith(tester, FakePlaces((_) => [for (var i = 0; i < 8; i++) _place('$i', 'Test Place $i')]));
    await _searchFor(tester, 'ramen');
    for (var i = 0; i < CravingSearch.offerRefineAfter; i++) {
      await _tapVisible(tester, find.text('Not this'));
      await _settle(tester);
    }
    await _tapVisible(tester, find.text('Narrow it down'));
    await _settle(tester);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640); // 568 x 320, sideways
    tester.view.viewInsets = const FakeViewPadding(bottom: 400); // 200 pt keyboard
    await _settle(tester);

    expect(tester.takeException(), isNull, reason: 'no overflow');
    expect(find.widgetWithText(TextField, 'e.g. cheaper, no seafood').hitTestable(), findsOneWidget);
  });

  testWidgets('the nav bar hides while a pick is showing and comes back after', (tester) async {
    await _homeWith(tester, FakePlaces((_) => [_place('a', 'Test Noodle House')]));
    expect(find.text('Saved'), findsOneWidget, reason: 'nav bar on Home');

    await _searchFor(tester, 'ramen');
    expect(find.text('Test Noodle House'), findsOneWidget);
    expect(find.text('Saved'), findsNothing, reason: 'no nav bar over the pick');

    await _tapVisible(tester, find.text('New craving'));
    await _settle(tester);
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('Home has no preset chips: the input shows a changing example instead', (tester) async {
    await _homeWith(tester, FakePlaces((_) => []));
    for (final label in ['Cozy ramen nearby', 'Tacos, open late', 'Something healthy']) {
      expect(find.text(label), findsNothing, reason: 'no preset chip "$label"');
    }
    expect(find.text('Try: cozy ramen, not too pricey'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 3600));
    expect(find.text('Try: tacos, open late'), findsOneWidget, reason: 'the example changes');
    expect(find.textContaining('Only places open right now'), findsOneWidget);
  });

  testWidgets('a guest is greeted without a name', (tester) async {
    await _homeWith(tester, FakePlaces((_) => []));
    expect(find.textContaining(RegExp(r'^Good (morning|afternoon|evening)$')), findsOneWidget);
    expect(find.byTooltip('Your profile'), findsOneWidget);
  });

  testWidgets('nothing matched reads like a chat with one-tap ideas and the input at the bottom', (tester) async {
    final places = FakePlaces((q) => q == 'qzxv' ? [] : [_place('a', 'Test Noodle House')])..intent = {'textQuery': 'qzxv'};
    await _homeWith(tester, places);
    await _searchFor(tester, 'qzxv');

    expect(find.textContaining("This search didn't find an open match"), findsOneWidget);
    expect(find.text('qzxv'), findsOneWidget, reason: "the guest's craving as a bubble");
    final input = tester.getCenter(find.widgetWithText(TextField, 'Tell me more…'));
    final answer = tester.getCenter(find.textContaining("This search didn't find an open match"));
    expect(input.dy, greaterThan(answer.dy), reason: 'the input sits below the answer, not mid-screen');

    await _tapVisible(tester, find.text('Something similar'));
    await _settle(tester);
    expect(places.queries, ['qzxv', 'something similar']);
    expect(places.previousIntents.last, {'textQuery': 'qzxv'});
    expect(find.text('Test Noodle House'), findsOneWidget);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('nothing fit: the chat lists the closest open places and a tap opens one, at ${scale}x text (TASK-UI-5)', (tester) async {
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final places = FakePlaces((_) => [
            _place('a', 'Test Noodle House'),
            _place('b', 'Sample Ramen Bar'),
            _place('c', 'Example Broth Shop'),
            _place('d', 'Fourth Test Diner'),
          ])
        ..matched = false;
      await _homeWith(tester, places);
      await _searchFor(tester, 'omakase');
      if (scale != 1) {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(640, 1136); // 320 x 568
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await _settle(tester);
      }
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(find.text('No exact match in this search.'), findsOneWidget);
      expect(find.text('These open places came closest.'), findsOneWidget);
      expect(find.textContaining(RegExp('nearby|nothing open', caseSensitive: false)), findsNothing);
      expect(find.text('Saved'), findsOneWidget, reason: 'the nav bar stays on the chat');
      for (final name in ['Test Noodle House', 'Sample Ramen Bar', 'Example Broth Shop']) {
        expect(find.text(name), findsOneWidget, reason: name);
      }
      expect(find.text('Fourth Test Diner'), findsNothing, reason: 'at most three');
      expect(find.textContaining('Ramen Restaurant · '), findsNWidgets(3), reason: "Google's kind, distance and price");
      expect(find.text('Open now'), findsNWidgets(3));
      expect(find.bySemanticsLabel(RegExp(r'^Sample Ramen Bar, Ramen Restaurant, .* away, Price \$\$, Open now$')), findsOneWidget,
          reason: 'one button, read whole');
      expect(tester.getSize(find.bySemanticsLabel(RegExp('^Sample Ramen Bar,'))).height, greaterThanOrEqualTo(48));
      expect(places.detailRequests, isEmpty, reason: 'nothing loads for a listed place');

      await _tapVisible(tester, find.text('Sample Ramen Bar'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(places.queries, ['omakase'], reason: 'opening a listed place is not a new search');
      expect(places.detailRequests, ['b']);
      expect(find.text("We didn't find an exact match. These are the closest results."), findsOneWidget);
      expect(find.text('Saved'), findsNothing, reason: 'the pick hides the nav bar, as always');
    });
  }

  testWidgets('a way forward from the closest places refines the same search, once, however fast it is tapped (TASK-UI-5)', (tester) async {
    final gate = Completer<List<Restaurant>>();
    final places = FakePlaces((q) => q == 'omakase' ? [_place('a', 'Test Noodle House')] : gate.future)
      ..matched = false
      ..intent = {'textQuery': 'omakase'};
    await _homeWith(tester, places);
    await _searchFor(tester, 'omakase');
    final way = find.text('Surprise me');
    await tester.ensureVisible(way);
    await tester.pump();
    await tester.tap(way);
    await tester.tap(way, warnIfMissed: false); // again, before the screen has redrawn
    await _settle(tester);
    expect(places.queries, ['omakase', 'surprise me'], reason: 'one refine');
    expect(places.excluded.last, ['a'], reason: 'the place the chat showed is not sent back');
    expect(places.understandRequests, hasLength(2));
    expect(places.previousIntents.last, {'textQuery': 'omakase'}, reason: 'the same search, changed');
    places.matched = true;
    gate.complete([_place('b', 'Sample Ramen Bar')]);
    await _settle(tester);
    expect(find.text('Sample Ramen Bar'), findsOneWidget);
    expect(find.text('surprise me'), findsNothing, reason: 'the pick, not the chat');
  });

  testWidgets('no answer in the chat claims anything about what is nearby (TASK-UI-5)', (tester) async {
    final places = FakePlaces((_) => [])..intent = {'textQuery': 'qzxv'};
    await _homeWith(tester, places);
    await _searchFor(tester, 'qzxv');
    final claims = find.textContaining(RegExp('nearby|nothing open', caseSensitive: false));
    expect(find.text("This search didn't find an open match for “qzxv”."), findsOneWidget);
    expect(claims, findsNothing);
    await _tapVisible(tester, find.text('Any cuisine'));
    await _settle(tester);
    expect(find.text("This search didn't find an open match."), findsOneWidget);
    expect(claims, findsNothing);
  });

  testWidgets('each message the guest sends is its own bubble in the thread', (tester) async {
    final places = FakePlaces((_) => [])..intent = {'textQuery': 'nice dinner'};
    await _homeWith(tester, places);
    await _searchFor(tester, 'nice dinner');
    for (final more in ['cheaper', 'something Asian fusion']) {
      await tester.enterText(find.widgetWithText(TextField, 'Tell me more…'), more);
      await tester.tap(find.byTooltip('Search again'));
      await _settle(tester);
    }
    expect(places.queries, ['nice dinner', 'cheaper', 'something Asian fusion'], reason: 'each refine sends only its words');
    for (final message in ['nice dinner', 'cheaper', 'something Asian fusion']) {
      expect(find.text(message), findsOneWidget, reason: '"$message" is its own bubble');
    }
    expect(find.textContaining('nice dinner cheaper'), findsNothing, reason: 'no run-on bubble or answer');
    expect(find.text("This search didn't find an open match."), findsOneWidget);
    // Oldest first, top to bottom.
    final ys = ['nice dinner', 'cheaper', 'something Asian fusion'].map((m) => tester.getCenter(find.text(m)).dy).toList();
    expect(ys[0] < ys[1] && ys[1] < ys[2], isTrue, reason: 'in the order sent');
  });

  testWidgets('a long thread on a small phone at large text keeps the newest reply in view', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final places = FakePlaces((_) => [])..intent = {'textQuery': 'x'};
    await _homeWith(tester, places);
    await _searchFor(tester, 'nice dinner');
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1136); // 320 x 568
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    await _settle(tester);
    for (final more in ['cheaper', 'something Asian fusion', 'quieter', 'open later', 'with a patio']) {
      await tester.enterText(find.widgetWithText(TextField, 'Tell me more…'), more);
      await tester.tap(find.byTooltip('Search again'));
      await _settle(tester);
    }
    expect(tester.takeException(), isNull, reason: 'no overflow');
    // The newest reply starts at the top of the view (read first); older messages are above, scrollable.
    final reply = tester.getRect(find.text("This search didn't find an open match."));
    final top = tester.getRect(find.text('New search')).bottom;
    expect(reply.top, greaterThanOrEqualTo(top), reason: 'newest reply starts in view');
    expect(reply.top, lessThan(top + 60), reason: 'newest reply at the top of the thread view');
    expect(find.text('nice dinner').hitTestable(), findsNothing, reason: 'the oldest scrolled up, still reachable');
  });

  testWidgets('a long thread on a short sideways phone keeps New search on screen', (tester) async {
    addTearDown(tester.view.reset);
    final places = FakePlaces((_) => [])..intent = {'textQuery': 'x'};
    await _homeWith(tester, places);
    await _searchFor(tester, 'nice dinner');
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640); // 568 x 320, sideways
    tester.view.viewInsets = const FakeViewPadding(bottom: 300); // keyboard up: the compact layout (< 300 pt)
    tester.platformDispatcher.textScaleFactorTestValue = 1.5; // tall suggestions below the reply
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _settle(tester);
    for (final more in ['cheaper', 'something Asian fusion', 'quieter']) {
      await tester.enterText(find.widgetWithText(TextField, 'Tell me more…'), more);
      await tester.tap(find.byTooltip('Search again'));
      await _settle(tester);
    }
    expect(tester.takeException(), isNull, reason: 'no overflow');
    expect(find.text('New search').hitTestable(), findsOneWidget, reason: 'starting over stays one tap away');
  });

  testWidgets('with almost no room (sideways, keyboard up) the chat still scrolls to the input', (tester) async {
    addTearDown(tester.view.reset);
    await _homeWith(tester, FakePlaces((_) => [])..intent = {'textQuery': 'x'});
    await _searchFor(tester, 'nice dinner');
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640); // 568 x 320
    tester.view.viewInsets = const FakeViewPadding(bottom: 520); // keyboard: ~60 pt left
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    final input = find.widgetWithText(TextField, 'Tell me more…');
    await tester.ensureVisible(input);
    await _settle(tester);
    expect(input.hitTestable(), findsOneWidget, reason: 'the input can be scrolled to');
  });

  testWidgets('compact chat: a reply taller than the view starts at its first line (TASK-UI-5)', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _homeWith(tester, FakePlaces((_) => [])..intent = {'textQuery': 'x'});
    await _searchFor(tester, 'nice dinner');
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640); // 568 x 320
    tester.view.viewInsets = const FakeViewPadding(bottom: 240); // keyboard: ~200 pt left, the compact layout
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Tell me more…'), 'cheaper');
    await _tapVisible(tester, find.byTooltip('Search again'));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    final reply = tester.getRect(find.text("This search didn't find an open match."));
    final view = tester.getRect(find.ancestor(of: find.text("This search didn't find an open match."), matching: find.byType(SingleChildScrollView)).first);
    expect(reply.height, greaterThan(view.height / 2), reason: 'the test needs a tall reply');
    expect(reply.top, greaterThanOrEqualTo(view.top - 1), reason: 'the first line is in view, not scrolled above it');
    expect(reply.top, lessThan(view.top + 40));
  });

  testWidgets('nothing matched on a short sideways phone with the keyboard up: the input stays usable', (tester) async {
    addTearDown(tester.view.reset);
    await _homeWith(tester, FakePlaces((_) => []));
    await _searchFor(tester, 'qzxv');
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640); // 568 x 320
    await _settle(tester);
    // Focus the field, then the keyboard opens and the layout switches to scrolling.
    await tester.tap(find.widgetWithText(TextField, 'Tell me more…'));
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 400); // 200 pt keyboard
    await _settle(tester);

    expect(tester.takeException(), isNull, reason: 'no overflow');
    final field = tester.state<EditableTextState>(find.byType(EditableText));
    expect(field.widget.focusNode.hasFocus, isTrue, reason: 'the keyboard stays up through the layout switch');
    await tester.ensureVisible(find.byTooltip('Search again'));
    await tester.pump();
    expect(find.byTooltip('Search again').hitTestable(), findsOneWidget);
  });

  testWidgets('the out-of-results screen fits a short phone with the keyboard open', (tester) async {
    addTearDown(tester.view.reset);
    await _homeWith(tester, FakePlaces((_) => [_place('a', 'Test Noodle House')]));
    await _searchFor(tester, 'a craving long enough to wrap the title onto several lines');
    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    expect(find.text('No more results from this search.'), findsOneWidget);

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1136); // 320 x 568, like an iPhone SE (1st gen)
    tester.view.viewInsets = const FakeViewPadding(bottom: 520); // keyboard: 260 pt
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    expect(find.text('New search'), findsOneWidget);
  });

  testWidgets('no results says so and offers a refine', (tester) async {
    await _homeWith(tester, FakePlaces((_) => []));
    await _searchFor(tester, 'ramen');
    expect(find.textContaining("This search didn't find an open match"), findsOneWidget);
    expect(find.text('New search'), findsOneWidget);
  });

  testWidgets('no network shows a message and Try again searches again', (tester) async {
    var offline = true;
    final places = FakePlaces(
        (_) => offline ? throw const PlacesSearchException(PlacesSearchError.network) : [_place('a', 'Test Noodle House')]);
    await _homeWith(tester, places);

    await _searchFor(tester, 'ramen');
    expect(find.text('No connection.'), findsOneWidget);

    offline = false;
    await tester.tap(find.text('Try again'));
    await _settle(tester);
    expect(find.text('Test Noodle House'), findsOneWidget);
    expect(places.queries, ['ramen', 'ramen']);
  });

  testWidgets('a failing function shows a message, and New search goes back', (tester) async {
    await _homeWith(tester, FakePlaces((_) => throw const PlacesSearchException(PlacesSearchError.server)));
    await _searchFor(tester, 'ramen');
    expect(find.text("Search isn't working right now."), findsOneWidget);

    await tester.tap(find.text('New search'));
    await _settle(tester);
    expect(find.text('What are you craving?'), findsOneWidget);
  });

  testWidgets('the card\'s close button goes back to Home without another search', (tester) async {
    final places = FakePlaces((_) => [_place('a', 'Test Noodle House'), _place('b', 'Sample Ramen Bar')]);
    await _homeWith(tester, places);
    await _searchFor(tester, 'ramen');
    expect(find.text('Test Noodle House'), findsOneWidget);

    await tester.tap(find.text('New craving'));
    await _settle(tester);

    expect(find.text('What are you craving?'), findsOneWidget);
    expect(find.text('Sample Ramen Bar'), findsNothing, reason: 'close is not No');
    expect(places.queries, ['ramen']);
  });

  testWidgets('a guest bookmark asks for an account and saves nothing; sign out clears the search', (tester) async {
    final session = await _homeWith(tester, FakePlaces((_) => [_place('a', 'Test Noodle House')]));
    await _searchFor(tester, 'ramen');
    expect(session.search.status, SearchStatus.showing);
    await tester.tap(find.byTooltip('Bookmark'));
    await _settle(tester);
    expect(find.text('Create an account to save places.'), findsOneWidget);
    expect(session.isBookmarked('a'), isFalse);
    expect(session.saved.items, isEmpty);

    session.signOut();
    await _settle(tester);
    expect(session.search.status, SearchStatus.idle);
    expect(session.search.query, isEmpty);
  });

  testWidgets('a too-long craving says so and offers no pointless retry', (tester) async {
    final places = FakePlaces((_) => [_place('a', 'Test Noodle House')]);
    await _homeWith(tester, places);
    await _searchFor(tester, 'x' * (CravingSearch.maxQueryLength + 1));
    expect(find.text('That craving is too long.'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    expect(find.text('New search'), findsOneWidget);
    expect(places.queries, isEmpty);
  });

  testWidgets("swiping the card decides like the buttons: left is Not this, right is Let's go", (tester) async {
    final places = FakePlaces((_) => [_place('a', 'Test Noodle House'), _place('b', 'Sample Ramen Bar')]);
    await _homeWith(tester, places);
    await _searchFor(tester, 'ramen');

    // A short drag springs back: nothing is decided.
    await tester.drag(find.text('Test Noodle House'), const Offset(-60, 0));
    await _settle(tester);
    expect(find.text('Test Noodle House'), findsOneWidget);

    // Far enough left: the next place, with no new request.
    await tester.drag(find.text('Test Noodle House'), const Offset(-400, 0));
    await _settle(tester);
    expect(find.text('Sample Ramen Bar'), findsOneWidget);
    expect(places.queries, ['ramen']);

    // Far enough right: the same directions sheet as the button.
    await tester.drag(find.text('Sample Ramen Bar'), const Offset(400, 0));
    await _settle(tester);
    expect(find.text('Navigate there'), findsOneWidget);
  });

  testWidgets('expired results ask for a fresh search', (tester) async {
    var now = DateTime(2026, 1, 1, 12);
    final places = FakePlaces((_) => [_place('a', 'Test Noodle House')]);
    final session = AppSession(
      locationService: const _FoundLocation(),
      search: CravingSearch(places: places, clock: () => now),
    );
    await tester.pumpWidget(MyApp(session: session));
    await tester.pump();
    await tester.tap(find.text('Continue as guest'));
    await _settle(tester);
    await _searchFor(tester, 'ramen');

    now = now.add(const Duration(minutes: 20));
    await _tapVisible(tester, find.text("Let's go"));
    await _settle(tester);
    expect(find.text('These results are out of date.'), findsOneWidget);
    expect(find.text('Navigate there'), findsNothing, reason: 'no directions from an old "open now"');

    await tester.tap(find.text('Search again'));
    await _settle(tester);
    expect(find.text('Test Noodle House'), findsOneWidget);
    expect(places.queries, ['ramen', 'ramen']);
  });

  for (final matched in [true, false]) {
    testWidgets('${matched ? 'a pick' : 'the closest-places list'} left open goes out of date at 15 minutes exactly, with no tap', (tester) async {
      var now = DateTime(2026, 1, 1, 12);
      final places = FakePlaces((_) => [_place('a', 'Test Noodle House')])..matched = matched;
      final session = AppSession(
        locationService: const _FoundLocation(),
        search: CravingSearch(places: places, clock: () => now),
      );
      await tester.pumpWidget(MyApp(session: session));
      await tester.pump();
      await tester.tap(find.text('Continue as guest'));
      await _settle(tester);
      await _searchFor(tester, 'ramen');
      expect(find.text('Test Noodle House'), findsOneWidget);
      expect(session.search.status, matched ? SearchStatus.showing : SearchStatus.closest);

      // Nothing is tapped and nothing else redraws Home: only its own timer.
      final left = session.search.untilNextChange!;
      now = now.add(left);
      await tester.pump(left);
      await tester.pump();
      expect(session.search.status, SearchStatus.expired);
      expect(find.text('These results are out of date.'), findsOneWidget);
      expect(find.text('Test Noodle House'), findsNothing, reason: 'no place stays on screen as open');
      expect(places.detailRequests, hasLength(matched ? 1 : 0));
    });
  }

  for (final scrollTo in [false, true]) {
    testWidgets('on a short screen a listed place below the fold counts as seen only ${scrollTo ? 'once' : 'if'} it is scrolled to (TASK-UI-5)', (tester) async {
      addTearDown(tester.view.reset);
      final places = FakePlaces((q) => q == 'omakase'
          ? [_place('a', 'Test Noodle House'), _place('b', 'Sample Ramen Bar'), _place('c', 'Example Broth Shop')]
          : <Restaurant>[])
        ..matched = false;
      await _homeWith(tester, places);
      // Short before the answer arrives, so no row is ever on a tall screen.
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1136, 640); // 568 x 320, sideways
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('craving-input')), 'omakase');
      await _tapVisible(tester, find.byTooltip('Search'));
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(places.queries, ['omakase']);
      final last = find.text('Example Broth Shop');
      final view = tester.getRect(find.ancestor(of: last, matching: find.byType(SingleChildScrollView)).first);
      expect(tester.getRect(last).top, greaterThan(view.bottom), reason: 'the test needs the last row below the fold');
      if (scrollTo) {
        await tester.ensureVisible(last);
        await _settle(tester);
      }
      await tester.enterText(find.widgetWithText(TextField, 'Tell me more…'), 'cheaper');
      await _tapVisible(tester, find.byTooltip('Search again'));
      await _settle(tester);
      expect(places.queries, hasLength(2));
      expect((places.excluded.last ?? const <String>[]).contains('c'), scrollTo,
          reason: scrollTo ? 'seen once scrolled to' : 'never on screen, so still eligible');
    });
  }

  testWidgets('a row that has not appeared yet cannot be used by touch or keyboard: no place opens and no search is sent (TASK-UI-5)', (tester) async {
    final gate = Completer<List<Restaurant>>();
    final places = FakePlaces((_) => gate.future)..matched = false;
    final session = await _homeWith(tester, places);
    await _searchFor(tester, 'omakase');
    gate.complete([_place('a', 'Test Noodle House')]);
    // The answer arrives; no time passes, so every piece is still invisible.
    await tester.pump();
    await tester.pump();
    expect(session.search.status, SearchStatus.closest);
    for (final label in ['Test Noodle House', 'Surprise me']) {
      await tester.ensureVisible(find.text(label));
      await tester.pump();
      await tester.tap(find.text(label), warnIfMissed: false);
      await tester.pump();
    }
    // A keyboard can't reach them either: Tab never lands on an unseen row.
    FocusNode rowFocus(String label) => Focus.of(tester.element(find.text(label)));
    for (final label in ['Test Noodle House', 'Surprise me']) {
      expect(rowFocus(label).canRequestFocus, isFalse, reason: '$label is not focusable before it appears');
    }
    for (var i = 0; i < 8; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus;
      expect(focused == rowFocus('Test Noodle House') || focused == rowFocus('Surprise me'), isFalse,
          reason: 'Tab skipped the unseen rows');
    }
    expect(session.search.status, SearchStatus.closest, reason: 'the place did not open');
    expect(places.detailRequests, isEmpty);
    expect(places.queries, ['omakase'], reason: 'no refine was sent');

    await _settle(tester); // now they are on screen
    expect(rowFocus('Test Noodle House').canRequestFocus, isTrue, reason: 'reachable by keyboard once shown');
    await _tapVisible(tester, find.text('Test Noodle House'));
    await _settle(tester);
    expect(session.search.status, SearchStatus.showing);
    expect(places.detailRequests, ['a']);
  });

  testWidgets('a pick that goes stale on a redraw brings the nav bar back with the out-of-date screen', (tester) async {
    var now = DateTime(2026, 1, 1, 12);
    final session = AppSession(
      locationService: const _FoundLocation(),
      search: CravingSearch(places: FakePlaces((_) => [_place('a', 'Test Noodle House')]), clock: () => now),
    );
    await tester.pumpWidget(MyApp(session: session));
    await tester.pump();
    await tester.tap(find.text('Continue as guest'));
    await _settle(tester);
    await _searchFor(tester, 'ramen');
    expect(find.text('Saved'), findsNothing);

    // Time passes with no tap; something else redraws Home.
    now = now.add(const Duration(minutes: 20));
    session.continueAsGuest(); // any change that redraws Home
    await _settle(tester);
    expect(find.text('These results are out of date.'), findsOneWidget);
    expect(session.search.status, SearchStatus.expired);
    expect(find.text('Saved'), findsOneWidget, reason: 'nav bar is back');
  });

  testWidgets('the directions sheet checks freshness again before opening Maps', (tester) async {
    var now = DateTime(2026, 1, 1, 12);
    final session = AppSession(
      locationService: const _FoundLocation(),
      search: CravingSearch(places: FakePlaces((_) => [_place('a', 'Test Noodle House')]), clock: () => now),
    );
    await tester.pumpWidget(MyApp(session: session));
    await tester.pump();
    await tester.tap(find.text('Continue as guest'));
    await _settle(tester);
    await _searchFor(tester, 'ramen');

    await _tapVisible(tester, find.text("Let's go"));
    await _settle(tester);
    expect(find.text('Navigate there'), findsOneWidget);

    now = now.add(const Duration(minutes: 20)); // the sheet stayed open
    await tester.tap(find.text('Navigate there'));
    await _settle(tester);
    expect(session.search.status, SearchStatus.expired);
    expect(find.text('These results are out of date.'), findsOneWidget);
  });

  testWidgets('coming back to the app after the results expire hides the card', (tester) async {
    var now = DateTime(2026, 1, 1, 12);
    final session = AppSession(
      locationService: const _FoundLocation(),
      search: CravingSearch(places: FakePlaces((_) => [_place('a', 'Test Noodle House')]), clock: () => now),
    );
    await tester.pumpWidget(MyApp(session: session));
    await tester.pump();
    await tester.tap(find.text('Continue as guest'));
    await _settle(tester);
    await _searchFor(tester, 'ramen');
    expect(find.text('Test Noodle House'), findsOneWidget);

    now = now.add(const Duration(minutes: 20));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _settle(tester);

    expect(find.text('Test Noodle House'), findsNothing);
    expect(find.text('These results are out of date.'), findsOneWidget);
  });

  testWidgets('no search runs while a typed place is still being looked up', (tester) async {
    final lookup = Completer<SearchLocation?>();
    final places = FakePlaces((_) => [_place('a', 'Test Noodle House')]);
    final session = AppSession(locationService: _SlowLookup(lookup), search: CravingSearch(places: places));
    await tester.pumpWidget(MyApp(session: session));
    await tester.pump();
    await tester.tap(find.text('Continue as guest'));
    await _settle(tester);

    final changing = session.useTypedPlace('Elsewhere Example');
    await _searchFor(tester, 'ramen');
    expect(find.textContaining('Still finding your location'), findsOneWidget);
    expect(places.queries, isEmpty, reason: 'it would have used the area being left');

    lookup.complete(const SearchLocation(latitude: 30, longitude: 40, label: 'Elsewhere Example'));
    await changing;
    await tester.pump(const Duration(seconds: 5)); // let the message bar go away
    await _settle(tester);
    await tester.tap(find.byTooltip('Search'));
    await _settle(tester);
    expect(places.locations.single.label, 'Elsewhere Example');
  });

  test('switching to device location during a typed lookup leaves search usable', () async {
    for (final typedFinishesFirst in [true, false]) {
      final lookup = Completer<SearchLocation?>();
      final session = AppSession(locationService: _SlowLookup(lookup));

      final typed = session.useTypedPlace('Elsewhere Example');
      expect(session.locationChanging, isTrue);
      if (typedFinishesFirst) {
        lookup.complete(const SearchLocation(latitude: 30, longitude: 40, label: 'Elsewhere Example'));
      }
      await session.useDeviceLocation();
      if (!typedFinishesFirst) {
        lookup.complete(const SearchLocation(latitude: 30, longitude: 40, label: 'Elsewhere Example'));
      }
      await typed;

      expect(session.locationChanging, isFalse, reason: 'typed finishes first: $typedFinishesFirst');
      expect(session.searchLocation?.label, 'Near you', reason: 'the newer device choice wins');
    }
  });

  test('a new search area drops the search, including one still waiting', () async {
    final slow = Completer<List<Restaurant>>();
    final session = AppSession(
      locationService: const _MovableLocation(),
      search: CravingSearch(places: FakePlaces((_) => slow.future)),
    );
    await session.useDeviceLocation();
    final pending = session.search.start('ramen', session.searchLocation!);

    await session.useTypedPlace('Elsewhere Example');
    slow.complete([_place('old-area', 'Old Area Noodles')]);
    await pending;

    expect(session.searchLocation?.label, 'Elsewhere Example');
    expect(session.search.status, SearchStatus.idle);
    expect(session.search.current, isNull);
  });

  testWidgets('a photo shows its author''s credit, and the card credits Google Maps', (tester) async {
    final places = FakePlaces(
      (_) => [
        const Restaurant(
          placeId: 'a',
          name: 'Test Noodle House',
          photoName: 'places/a/photos/p',
          photoAuthor: 'Test Photographer',
          latitude: 10.001,
          longitude: 20.001,
        ),
      ],
      photo: (_) => Uint8List.fromList([1, 2, 3]),
    );
    await _homeWith(tester, places);
    await _searchFor(tester, 'ramen');
    expect(find.text('Photo: Test Photographer'), findsOneWidget);
    expect(find.bySemanticsLabel('Google Maps'), findsOneWidget);
  });

  testWidgets('the credit names every author and links to the photo on Google Maps', (tester) async {
    final places = FakePlaces(
      (_) => [
        const Restaurant(
          placeId: 'a',
          name: 'Test Noodle House',
          photoName: 'places/a/photos/p',
          photoAuthors: [
            PhotoAuthor(
              name: 'Test Photographer',
              uri: 'https://maps.google.com/maps/contrib/fake',
              avatarUri: 'https://lh3.googleusercontent.com/a/fake',
            ),
            PhotoAuthor(name: 'Second Tester'),
            PhotoAuthor(name: 'Third Tester'),
            PhotoAuthor(name: 'Fourth Tester With A Much Longer Fictional Name Than Fits On One Line'),
          ],
          photoMapsUri: 'https://www.google.com/maps/place//data=fake',
          latitude: 10.001,
          longitude: 20.001,
        ),
      ],
      photo: (_) => Uint8List.fromList([1, 2, 3]),
    );
    await _homeWith(tester, places);
    await _searchFor(tester, 'ramen');
    expect(find.text('Photo: Test Photographer'), findsOneWidget);
    expect(find.text('Second Tester'), findsOneWidget);
    expect(find.text('View on Google Maps'), findsOneWidget);
    expect(find.text('Fourth Tester With A Much Longer Fictional Name Than Fits On One Line'), findsOneWidget);
    // Screen readers can open each link, not just read it.
    expect(
      tester.getSemantics(find.bySemanticsLabel('View photo on Google Maps')),
      isSemantics(isLink: true, hasTapAction: true),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Photo by Test Photographer')),
      isSemantics(isLink: true, hasTapAction: true),
    );
    expect(find.text('T'), findsNWidgets(2), reason: 'initials until avatars load');
    expect(places.avatarRequests, ['https://lh3.googleusercontent.com/a/fake']);
  });

  testWidgets('photo credits fit a narrow phone at the largest text size', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final places = FakePlaces(
      (_) => [
        const Restaurant(
          placeId: 'a',
          name: 'Test Noodle House',
          photoName: 'places/a/photos/p',
          photoAuthors: [PhotoAuthor(name: 'Test Photographer With A Long Fictional Name', uri: 'https://maps.google.com/maps/contrib/fake')],
          photoMapsUri: 'https://www.google.com/maps/place//data=fake',
          latitude: 10.001,
          longitude: 20.001,
        ),
      ],
      photo: (_) => Uint8List.fromList([1, 2, 3]),
    );
    await _homeWith(tester, places);
    await _searchFor(tester, 'ramen');
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1136); // 320 x 568
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await _settle(tester);

    expect(tester.takeException(), isNull, reason: 'no overflow');
    expect(find.text('Photo: Test Photographer With A Long Fictional Name'), findsOneWidget);
    expect(find.text('View on Google Maps'), findsOneWidget);
  });

  testWidgets('no photo means no photo credit', (tester) async {
    await _homeWith(tester, FakePlaces((_) => [_place('a', 'Test Noodle House')]));
    await _searchFor(tester, 'ramen');
    expect(find.textContaining('Photo:'), findsNothing);
    expect(find.bySemanticsLabel('Google Maps'), findsOneWidget);
  });

  test('prices: 0 is Free, 1–4 are dollar signs, anything else is hidden', () {
    expect(priceLabel(0), 'Free');
    expect(priceLabel(1), r'$');
    expect(priceLabel(4), r'$$$$');
    expect(priceLabel(null), isNull);
    expect(priceLabel(5), isNull);
  });

  test('Yes opens directions to the exact place, not a name search', () {
    final uri = directionsUri(_place('fake-place-1', 'Test Noodle House'))!;
    expect(uri.host, 'www.google.com');
    expect(uri.path, '/maps/dir/');
    expect(uri.queryParameters['destination'], '10.001,20.001');
    expect(uri.queryParameters['destination_place_id'], 'fake-place-1');
    expect(uri.toString(), isNot(contains('Noodle')));
    expect(directionsUri(const Restaurant(placeId: 'x', name: 'No Coordinates')), isNull);
  });
}

/// Device location near 10,20; any typed place is somewhere else.
class _MovableLocation extends LocationService {
  const _MovableLocation();
  @override
  Future<LocationResult> current() async => const LocationResult.found(_nearby);
  @override
  Future<SearchLocation?> lookUp(String place) async =>
      SearchLocation(latitude: 30, longitude: 40, label: place.trim());
}

/// Device location near 10,20; a typed place resolves only when the test says.
class _SlowLookup extends LocationService {
  const _SlowLookup(this.lookup);
  final Completer<SearchLocation?> lookup;
  @override
  Future<LocationResult> current() async => const LocationResult.found(_nearby);
  @override
  Future<SearchLocation?> lookUp(String place) => lookup.future;
}

/// Scrolls a button into view before tapping it, as a user would.
Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
}
