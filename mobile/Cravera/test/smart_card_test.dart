// Smart card (TASK-UI-4): the card's details states (loading, loaded,
// partial, failed), the full page from a search, and the accessibility
// guidelines at 1x and 2x. Fictional data only; the network and GPS are faked.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cravera/core/session.dart';
import 'package:cravera/main.dart';
import 'package:cravera/models/place_details.dart';
import 'package:cravera/models/restaurant.dart';
import 'package:cravera/services/craving_search.dart';
import 'package:cravera/services/location_service.dart';
import 'package:cravera/widgets/place_details_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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
      address: '$id Example St, Testville',
      priceLevel: 2,
      rating: 4.5,
      latitude: 10.001,
      longitude: 20.001,
      distanceMeters: 150,
    );

const _full = PlaceDetails(
  placeId: 'a',
  editorialSummary: 'A fictional noodle shop for tests.',
  reviewSummary: 'People like the broth.',
  reviewSummaryDisclosure: 'Summarized with Gemini',
  take: 'A cozy spot for a warm bowl. You asked for ramen, and reviewers praise the broth.',
  takeWhatItIs: 'A cozy spot for a warm bowl.',
  takeWhy: 'You asked for ramen, and reviewers praise the broth.',
  takeNotMentioned: ['vegan', 'quiet'],
  takeMentioned: ['peanuts'],
  takeIsAi: true,
  attributes: {'takeout': true, 'outdoorSeating': false},
  websiteUri: 'https://example.com/menu',
  photos: [
    DetailPhoto(
      name: 'places/a/photos/p1',
      authors: [
        PhotoAuthor(name: 'A Very Long Fictional Photographer Name For Testing', uri: 'https://maps.google.com/maps/contrib/fake'),
        PhotoAuthor(name: 'A Second Fictional Photographer With An Even Longer Name', uri: 'https://maps.google.com/maps/contrib/fake2'),
        PhotoAuthor(name: 'Li', uri: 'https://maps.google.com/maps/contrib/fake3'),
      ],
    ),
  ],
  mapsUri: 'https://maps.google.com/?cid=fake',
  reviews: [PlaceReview(authorName: 'Test Reviewer', rating: 5, relativeTime: 'a week ago', text: 'Lovely broth.')],
);

Future<void> _settle(WidgetTester tester) async {
  // The orb animates forever, so pumpAndSettle never finishes. Step time instead.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A real, all-black 8 x 8 PNG, so gallery photos decode for real.
final _photo = Uint8List.fromList(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAADElEQVR4nGNgGB4AAADIAAGtQHYiAAAAAElFTkSuQmCC'));

/// A guest searches "ramen"; [details] answers each place's details.
Future<FakePlaces> _card(WidgetTester tester, FutureOr<PlaceDetails?> Function(String id) details,
    {bool matched = true, List<Restaurant>? results, CravingSearch Function(FakePlaces places)? makeSearch, DateTime Function()? serverClock}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(412, 915);
  addTearDown(tester.view.reset);
  final places = FakePlaces((_) => results ?? [_place('a', 'Test Noodle House'), _place('b', 'Sample Ramen Bar')], photo: (_) => _photo)
    ..detailsAnswer = details
    ..matched = matched
    ..serverClock = serverClock;
  final session = AppSession(locationService: const _FoundLocation(), search: makeSearch?.call(places) ?? CravingSearch(places: places));
  await tester.pumpWidget(MyApp(session: session));
  await tester.pump();
  await tester.tap(find.text('Continue as guest'));
  await _settle(tester);
  await tester.enterText(find.byKey(const Key('craving-input')), 'ramen');
  await tester.tap(find.byTooltip('Search'));
  await _settle(tester);
  if (!matched) {
    // Nothing fit: the chat lists the closest places; open the first as the pick.
    await _tapVisible(tester, find.text((results ?? const [])
        .map((r) => r.name)
        .firstWhere((_) => true, orElse: () => 'Test Noodle House')));
    await _settle(tester);
  }
  return places;
}

Future<void> _tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
}

Future<void> _meetsAll(WidgetTester tester) async {
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
  await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
  await expectLater(tester, meetsGuideline(textContrastGuideline));
}

/// Runs the guidelines on every screenful of [scrollable], in overlapping
/// steps down to its end.
Future<void> _meetsAllWhileScrolling(WidgetTester tester, Finder scrollable) async {
  final position = tester.state<ScrollableState>(scrollable).position;
  position.jumpTo(0);
  await _settle(tester);
  for (var step = 0; step < 40; step++) {
    await _meetsAll(tester);
    if (position.pixels >= position.maxScrollExtent) break;
    position.jumpTo((position.pixels + position.viewportDimension * 0.6).clamp(0, position.maxScrollExtent));
    await _settle(tester);
  }
  expect(position.pixels, position.maxScrollExtent, reason: 'checked down to the end');
}

final _page = find.descendant(of: find.byType(PlacePage), matching: find.byType(Scrollable)).first;

void main() {
  testWidgets('loading: Cravera reads up on the place; No still works meanwhile', (tester) async {
    final gate = Completer<PlaceDetails?>();
    final places = await _card(tester, (id) => id == 'a' ? gate.future : null);
    expect(find.text('Test Noodle House'), findsOneWidget);
    expect(find.text('Cravera is reading up on this place…'), findsOneWidget);
    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    expect(find.text('Sample Ramen Bar'), findsOneWidget);
    expect(places.detailRequests, ['a', 'b'], reason: 'each shown place loads its own, once');
    gate.complete(_full);
    await _settle(tester);
    expect(find.text('A cozy spot for a warm bowl.'), findsNothing, reason: 'a late answer for the previous place stays off this card');
  });

  testWidgets('loaded: the card shows the take, about, what people say and offers; the full page shows the rest', (tester) async {
    await _card(tester, (_) => _full);
    expect(find.text("Cravera's take"), findsOneWidget);
    // TASK-008: two labelled notes under the one heading, not the joined text.
    expect(find.text('WHAT IT IS'), findsOneWidget);
    expect(find.text('A cozy spot for a warm bowl.'), findsOneWidget);
    expect(find.text('WHY IT SUITS YOU'), findsOneWidget);
    expect(find.text('You asked for ramen, and reviewers praise the broth.'), findsOneWidget);
    expect(find.textContaining('warm bowl. You asked'), findsNothing);
    // What the guest asked for and Google's data lacks, in the server's own sentence.
    expect(
      find.text("Google's data for this place doesn't mention: vegan, quiet. Google's data or reviews mention: peanuts. Read them before you decide. Check with the restaurant if it matters."),
      findsOneWidget,
    );
    expect(find.text('AI take, based on Google data and reviews'), findsOneWidget);
    expect(find.text('A fictional noodle shop for tests.'), findsOneWidget);
    expect(find.text('People like the broth.'), findsOneWidget);
    expect(find.text('Summarized with Gemini'), findsOneWidget, reason: "Google's disclosure");
    expect(find.text('Takeout'), findsOneWidget);
    expect(find.text('No outdoor seating'), findsNothing, reason: 'the card lists only what it offers');

    await _tapVisible(tester, find.text('See full page'));
    await _settle(tester);
    expect(find.byType(PlacePage), findsOneWidget);
    await tester.scrollUntilVisible(find.text('No outdoor seating'), 200, scrollable: _page);
    expect(find.text('Amenities'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Website & menu'), 200, scrollable: _page);
    await tester.scrollUntilVisible(find.text('Lovely broth.'), 300, scrollable: _page);
    expect(find.text('Test Reviewer'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byType(PlacePage), findsNothing);
    expect(find.text('Test Noodle House'), findsOneWidget, reason: 'back on the same card');
  });

  testWidgets('partial: no photos, reviews or take leaves those out, card and page still work', (tester) async {
    await _card(tester, (id) => PlaceDetails(placeId: id, editorialSummary: 'Only an about line.'));
    expect(find.text("Cravera's take"), findsNothing);
    expect(find.text('What people say'), findsNothing);
    expect(find.text('Only an about line.'), findsOneWidget);
    await _tapVisible(tester, find.text('See full page'));
    await _settle(tester);
    expect(find.text('Reviews'), findsNothing);
    expect(find.text('Amenities'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a template take is labelled as Google data, not AI', (tester) async {
    await _card(tester, (id) => PlaceDetails(placeId: id, take: 'A ramen restaurant with takeout.'));
    expect(find.text('Based on Google data'), findsOneWidget);
    expect(find.text('AI take, based on Google data and reviews'), findsNothing);
    // One note from a server built before TASK-008: shown as it is, with no note labels.
    expect(find.text('A ramen restaurant with takeout.'), findsOneWidget);
    expect(find.text('WHAT IT IS'), findsNothing);
    expect(find.text('WHY IT SUITS YOU'), findsNothing);
  });

  testWidgets('the take without "Why it suits you" shows only "What it is"; a screen reader hears each label as a heading (TASK-008)', (tester) async {
    final handle = tester.ensureSemantics();
    await _card(tester, (id) => PlaceDetails(placeId: id, take: 'A ramen restaurant with takeout.', takeWhatItIs: 'A ramen restaurant with takeout.'));
    expect(find.text('WHAT IT IS'), findsOneWidget);
    expect(find.text('A ramen restaurant with takeout.'), findsOneWidget);
    expect(find.text('WHY IT SUITS YOU'), findsNothing);
    expect(find.textContaining("doesn't mention"), findsNothing, reason: 'nothing to confirm, no line');
    expect(find.textContaining('Check with the restaurant'), findsNothing);
    expect(tester.getSemantics(find.text('WHAT IT IS')), isSemantics(label: 'What it is', isHeader: true));
    handle.dispose();

    // Google's own answer for what the guest asked (TASK-012): said in the take, on its own or with the rest.
    await _card(
      tester,
      (id) => PlaceDetails(
        placeId: id,
        take: 'A ramen restaurant.',
        takeWhatItIs: 'A ramen restaurant.',
        takePerGoogle: const ['Delivery: no, per Google', 'Takeout: yes, per Google'],
        takeNotMentioned: const ['vegan'],
      ),
    );
    expect(
      find.text("Delivery: no, per Google. Takeout: yes, per Google. Google's data for this place doesn't mention: vegan. Check with the restaurant if it matters."),
      findsOneWidget,
    );
    await _card(
      tester,
      (id) => PlaceDetails(placeId: id, take: 'A ramen restaurant.', takeWhatItIs: 'A ramen restaurant.', takePerGoogle: const ['Delivery: no, per Google']),
    );
    expect(find.text('Delivery: no, per Google. Check with the restaurant if it matters.'), findsOneWidget);

    // Only words the data has, and a cut list: the line says so.
    await _card(
      tester,
      (id) => PlaceDetails(placeId: id, take: 'A ramen restaurant.', takeWhatItIs: 'A ramen restaurant.', takeMentioned: const ['peanuts', 'dog'], takeMore: true),
    );
    expect(find.text("Google's data or reviews mention: peanuts, dog, and more. Read them before you decide. Check with the restaurant if it matters."), findsOneWidget);

    final both = tester.ensureSemantics();
    await _card(tester, (_) => _full);
    expect(tester.getSemantics(find.text('WHY IT SUITS YOU')), isSemantics(label: 'Why it suits you', isHeader: true));
    both.dispose();
  });

  testWidgets('failed: the search facts stay, with Try again (one more request); No and Yes keep working', (tester) async {
    PlaceDetails? answer;
    final places = await _card(tester, (_) => answer);
    expect(find.text("Couldn't load more about this place."), findsOneWidget);
    expect(find.text('Test Noodle House'), findsOneWidget);
    expect(find.text('a Example St, Testville'), findsOneWidget, reason: 'search facts stay');
    await _settle(tester);
    expect(places.detailRequests, ['a'], reason: 'rebuilds share the one request');

    answer = _full;
    await _tapVisible(tester, find.widgetWithText(TextButton, 'Try again'));
    await _settle(tester);
    expect(places.detailRequests, ['a', 'a'], reason: 'Try again spends exactly one more');
    expect(find.text('A cozy spot for a warm bowl.'), findsOneWidget);

    await _tapVisible(tester, find.text("Let's go"));
    await _settle(tester);
    expect(find.text('Navigate there'), findsOneWidget, reason: 'Yes works');
  });

  const closest = "We didn't find an exact match. These are the closest results.";

  testWidgets('No through every closest result: "no more results", never "every open match"', (tester) async {
    await _card(tester, (_) => _full, matched: false);
    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    await _tapVisible(tester, find.text('Not this'));
    await _settle(tester);
    expect(find.text('No more results from this search.'), findsOneWidget);
    expect(find.textContaining('every open match'), findsNothing);
  });

  testWidgets("hours wrap at 2x text on a small phone: both service windows stay whole", (tester) async {
    const split = '11:30 AM – 2:30 PM, 5:00 – 9:30 PM';
    // A place on UTC, closing in 3 hours; its clock time and date as the server sends them.
    final nowUtc = DateTime.now().toUtc();
    final closes = nowUtc.add(const Duration(hours: 3));
    final hours = Restaurant(
      placeId: 'h', name: 'Test Split House', latitude: 10.001, longitude: 20.001,
      closesAt: closes, closesLocal: closes.toIso8601String().substring(0, 16),
      hoursToday: split, hoursDate: nowUtc.toIso8601String().substring(0, 10),
      dayEndsAt: DateTime.utc(nowUtc.year, nowUtc.month, nowUtc.day + 1),
    );
    await _card(tester, (_) => null, results: [hours], serverClock: () => DateTime.now().toUtc());
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'nothing overflows');
    expect(find.text('Today $split'), findsOneWidget, reason: 'the whole line, not cut');
    expect(tester.getSize(find.text('Today $split')).width, lessThanOrEqualTo(320 - 40), reason: 'fits the card, wrapped');
    expect(find.textContaining('Open until'), findsOneWidget);
  });

  testWidgets('waking from deep sleep before closing: the card still goes at closing, with no tap', (tester) async {
    final searchedAt = DateTime.utc(2026, 1, 1, 20);
    var phone = searchedAt;
    var watch = Duration.zero;
    final place = Restaurant(
      placeId: 'z', name: 'Test Late House', latitude: 10.001, longitude: 20.001,
      closesAt: searchedAt.add(const Duration(minutes: 12)),
    );
    await _card(tester, (_) => null,
        results: [place],
        serverClock: () => searchedAt,
        makeSearch: (places) => CravingSearch(places: places, clock: () => phone, elapsed: () => watch));
    expect(find.text('Test Late House'), findsOneWidget);

    phone = phone.add(const Duration(minutes: 10)); // deep sleep: the wall clock moved, timers didn't
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('Test Late House'), findsOneWidget, reason: 'still 2 minutes to closing');

    phone = phone.add(const Duration(minutes: 2, seconds: 2));
    watch += const Duration(minutes: 2, seconds: 2);
    await tester.pump(const Duration(minutes: 2, seconds: 2));
    await tester.pump();
    expect(find.text('Test Late House'), findsNothing, reason: 'gone at closing, without waiting out the pre-sleep timer');
  });

  testWidgets('the card goes at the closing moment itself, not a second later', (tester) async {
    final searchedAt = DateTime.utc(2026, 1, 1, 20);
    var phone = searchedAt;
    var watch = Duration.zero;
    final place = Restaurant(
      placeId: 'x', name: 'Test Exact House', latitude: 10.001, longitude: 20.001,
      closesAt: searchedAt.add(const Duration(minutes: 2)),
    );
    await _card(tester, (_) => null,
        results: [place],
        serverClock: () => searchedAt,
        makeSearch: (places) => CravingSearch(places: places, clock: () => phone, elapsed: () => watch));
    expect(find.text('Test Exact House'), findsOneWidget);
    phone = phone.add(const Duration(minutes: 2));
    watch += const Duration(minutes: 2);
    await tester.pump(const Duration(minutes: 2));
    await tester.pump();
    expect(find.text('Test Exact House'), findsNothing);
  });

  testWidgets('a normal answer shows no closest-matches note', (tester) async {
    await _card(tester, (_) => _full);
    expect(find.text(closest), findsNothing);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('nothing fit: every card says these are the closest matches, readable at ${scale}x text (TASK-006)', (tester) async {
      final handle = tester.ensureSemantics();
      await _card(tester, (_) => _full, matched: false);
      if (scale != 1) {
        tester.view.physicalSize = const Size(320, 568);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _settle(tester);
      }
      expect(find.text(closest), findsOneWidget);
      final card = find.ancestor(of: find.text('See full page'), matching: find.byType(Scrollable)).first;
      await _meetsAllWhileScrolling(tester, card);
      expect(tester.takeException(), isNull, reason: 'nothing overflows');
      await _tapVisible(tester, find.text('Not this'));
      await _settle(tester);
      expect(find.text('Sample Ramen Bar'), findsOneWidget);
      expect(find.text(closest), findsOneWidget, reason: 'the next place of that answer is only close too');
      handle.dispose();
    });
  }

  for (final (scale, bold) in [(1.0, false), (2.0, false), (2.0, true)]) {
    testWidgets('the loaded card and its full page meet the accessibility guidelines at ${scale}x text${bold ? ', Bold Text' : ''}', (tester) async {
      final handle = tester.ensureSemantics();
      if (bold) {
        tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(boldText: true);
        addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      }
      await _card(tester, (_) => _full);
      if (scale != 1) {
        tester.view.physicalSize = const Size(320, 568);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _settle(tester);
      }
      // The card's own scroll view: the one holding "See full page".
      final card = find.ancestor(of: find.text('See full page'), matching: find.byType(Scrollable)).first;
      await _meetsAllWhileScrolling(tester, card);
      await tester.ensureVisible(find.text('See full page'));
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'nothing overflows on the card');

      await tester.tap(find.text('See full page'));
      await _settle(tester);
      // Decode the gallery photo for real, so its credit shows.
      final image = find.descendant(of: find.byType(PlacePage), matching: find.byWidgetPredicate((w) => w is Image && w.image is MemoryImage));
      expect(image, findsWidgets);
      await tester.runAsync(() => precacheImage(tester.widget<Image>(image.first).image, tester.element(image.first)));
      await _settle(tester);
      for (final name in ['Photo: A Very Long Fictional Photographer Name For Testing', 'A Second Fictional Photographer With An Even Longer Name', 'Li']) {
        final credit = find.descendant(of: find.byType(PlacePage), matching: find.text(name));
        expect(credit, findsOneWidget, reason: 'every author is credited, in full');
        final gallery = find.ancestor(of: credit, matching: find.byType(ListView)).first;
        expect(tester.getRect(credit).bottom, lessThanOrEqualTo(tester.getRect(gallery).bottom), reason: 'not clipped by the gallery');
      }
      final shortLink = find.ancestor(of: find.descendant(of: find.byType(PlacePage), matching: find.text('Li')), matching: find.byType(InkWell)).first;
      expect(tester.getSize(shortLink).width, greaterThanOrEqualTo(48), reason: 'a short name is still a 48 dp tap target');
      await _meetsAllWhileScrolling(tester, _page);
      expect(find.text('Lovely broth.'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'nothing overflows on the full page');
      handle.dispose();
    });
  }
}
