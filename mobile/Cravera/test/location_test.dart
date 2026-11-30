import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cravera/core/session.dart';
import 'package:cravera/main.dart';
import 'package:cravera/services/location_service.dart';

/// Stands in for GPS and the geocoder. Places it knows are fictional.
class FakeLocationService extends LocationService {
  FakeLocationService(this.deviceResult);

  LocationResult deviceResult;
  int deviceCalls = 0;

  @override
  Future<LocationResult> current() async {
    deviceCalls++;
    return deviceResult;
  }

  /// Holds back the answer for "Slowtown" until completed.
  final slow = Completer<void>();
  final lookUps = <String>[];

  @override
  Future<SearchLocation?> lookUp(String place) async {
    lookUps.add(place.trim());
    if (place.trim() == 'Nowhere Lane') return null;
    if (place.trim() == 'Slowtown') await slow.future;
    // A place the phone can name: the match is another Springfield than meant.
    if (place.trim() == 'Springfield') {
      return const SearchLocation(
        latitude: 5,
        longitude: 6,
        label: 'Springfield, Testshire',
        matchedAddress: 'Springfield, Testshire, Testland',
        matchedNear: '1 Sample Road',
      );
    }
    // Found, but the phone couldn't name the spot: the typed words stay.
    return SearchLocation(latitude: 1, longitude: 2, label: place.trim());
  }
}

const _nearby = SearchLocation(latitude: 10, longitude: 20, label: 'Near you', isDevice: true);

/// A phone that finds the spot but never answers when asked to name it.
class _NeverNames extends LocationService {
  @override
  Future<LocationResult> current() async => const LocationResult.found(_nearby);

  @override
  Future<({double latitude, double longitude})?> findSpot(String query) async => (latitude: 7.0, longitude: 8.0);

  @override
  Future<AddressParts?> nameSpot(double latitude, double longitude) => Completer<AddressParts?>().future;
}

Future<void> _enterAsGuest(WidgetTester tester, AppSession session) async {
  await tester.pumpWidget(MyApp(session: session));
  await tester.pump();
  await tester.tap(find.text('Continue as guest'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// The logo animates forever, so pumpAndSettle never finishes. Step time instead.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('home asks for device location and shows it', (tester) async {
    final fake = FakeLocationService(const LocationResult.found(_nearby));
    final session = AppSession(locationService: fake);

    await _enterAsGuest(tester, session);
    await tester.pump();

    expect(fake.deviceCalls, 1);
    expect(session.searchLocation?.label, 'Near you');
    expect(find.text('Near you'), findsOneWidget);
  });

  testWidgets('denied location falls back to a typed place', (tester) async {
    final fake = FakeLocationService(const LocationResult.failed(LocationProblem.denied));
    final session = AppSession(locationService: fake);

    await _enterAsGuest(tester, session);
    await tester.pump();

    expect(session.searchLocation, isNull);
    expect(find.textContaining('Location permission was denied.'), findsOneWidget);

    await tester.tap(find.byTooltip('Change location'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField).last, '1 Example Street');
    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(find.text('Your phone found a spot'), findsOneWidget, reason: "the phone couldn't name it, and says so");
    expect(session.searchLocation, isNull, reason: 'nothing is set until it is confirmed');
    await tester.tap(find.text('Search here'));
    await _settle(tester);

    expect(session.searchLocation?.label, '1 Example Street');
    expect(find.text('1 Example Street'), findsOneWidget);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('a typed place shows the address the phone matched before anything changes, at ${scale}x text (TASK-UI-5)', (tester) async {
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final fake = FakeLocationService(const LocationResult.found(_nearby));
      final session = AppSession(locationService: fake);
      await _enterAsGuest(tester, session);
      await tester.pump();
      if (scale != 1) {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(640, 1136); // 320 x 568
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await _settle(tester);
      }

      await tester.tap(find.byTooltip('Change location'));
      await _settle(tester);
      await tester.enterText(find.byType(TextField).last, 'Springfield');
      await tester.tap(find.text('Find'));
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(find.text('Your phone matched'), findsOneWidget);
      expect(find.text('Springfield, Testshire, Testland'), findsOneWidget, reason: 'the matched address, in full');
      expect(find.text('Near 1 Sample Road'), findsOneWidget, reason: 'and the street the phone picked');
      expect(find.bySemanticsLabel('Your phone matched Springfield, Testshire, Testland, near 1 Sample Road'), findsOneWidget);
      expect(session.searchLocation?.label, 'Near you', reason: 'nothing is set until "Search here"');

      // Not the place meant: back to the field, the words kept.
      await tester.ensureVisible(find.text('Not the right place? Edit'));
      await tester.tap(find.text('Not the right place? Edit'));
      await _settle(tester);
      expect(find.text('Your phone matched'), findsNothing);
      expect(find.widgetWithText(TextField, 'Springfield'), findsOneWidget, reason: 'the typed words are kept');
      expect(session.searchLocation?.label, 'Near you');

      await tester.tap(find.text('Find'));
      await _settle(tester);
      await tester.ensureVisible(find.text('Search here'));
      await tester.tap(find.text('Search here'));
      await _settle(tester);
      expect(session.searchLocation?.latitude, 5);
      expect(session.searchLocation?.label, 'Springfield, Testshire');
      expect(find.text('Springfield, Testshire'), findsOneWidget, reason: 'the chip names the matched place, not the typed words');
      expect(tester.takeException(), isNull, reason: 'no overflow');
    });
  }

  testWidgets('on a short window at large text the place sheet fills it but stays below the status bar, and scrolls', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final session = AppSession(locationService: FakeLocationService(const LocationResult.found(_nearby)));
    await _enterAsGuest(tester, session);
    await tester.pump();
    await tester.tap(find.byTooltip('Change location'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField).last, 'Springfield');
    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(find.text('Your phone matched'), findsOneWidget);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640); // 568 x 320, sideways
    tester.view.padding = const FakeViewPadding(top: 80); // 40 dp
    tester.view.viewPadding = const FakeViewPadding(top: 80);
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    await _settle(tester);
    tester.takeException(); // Home behind the sheet is not this test's subject
    final title = find.text('Where should I search?');
    final sheet = tester.getRect(find.ancestor(of: title, matching: find.byType(SingleChildScrollView)).first);
    expect(sheet.height, greaterThan(250), reason: 'the test needs a sheet that fills the window');
    expect(sheet.top, greaterThanOrEqualTo(40), reason: 'clear of the status bar');
    expect(tester.getRect(title).top, greaterThanOrEqualTo(40));
    await tester.ensureVisible(find.text('Search here'));
    await _settle(tester);
    expect(find.text('Search here').hitTestable(), findsOneWidget, reason: 'the button can be scrolled to');
    await tester.tap(find.text('Search here'));
    await _settle(tester);
    expect(session.searchLocation?.label, 'Springfield, Testshire');
  });

  testWidgets('on a short sideways phone at 2x text with the keyboard up, a place can still be typed, found and confirmed', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final session = AppSession(locationService: FakeLocationService(const LocationResult.found(_nearby)));
    await _enterAsGuest(tester, session);
    await tester.pump();
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640); // 568 x 320, sideways
    tester.view.padding = const FakeViewPadding(top: 48); // 24 dp status bar
    tester.view.viewPadding = const FakeViewPadding(top: 48);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await _settle(tester);
    tester.takeException(); // Home behind the sheet is not this test's subject
    await tester.tap(find.byTooltip('Change location'));
    await _settle(tester);
    // The field takes focus as the sheet opens, so the keyboard comes up: 200 of 320 dp.
    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    const keyboardTop = 320.0 - 200.0;
    final field = find.byType(TextField).last;
    final sheet = find.ancestor(of: field, matching: find.byType(SingleChildScrollView)).first;
    expect(tester.getRect(sheet).top, greaterThanOrEqualTo(24), reason: 'below the status bar');
    expect(tester.getRect(sheet).bottom, lessThanOrEqualTo(keyboardTop), reason: 'above the keyboard');
    await tester.ensureVisible(field);
    await _settle(tester);
    expect(field.hitTestable(), findsOneWidget, reason: 'the field can be reached');
    await tester.enterText(field, 'Springfield');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _settle(tester);
    expect(find.text('Your phone matched'), findsOneWidget);
    for (final control in [find.text('Search here'), find.byTooltip('Close')]) {
      await tester.ensureVisible(control);
      await _settle(tester);
      expect(control.hitTestable(), findsOneWidget, reason: 'can be scrolled to, above the keyboard');
      expect(tester.getRect(control).bottom, lessThanOrEqualTo(keyboardTop));
    }
    await tester.ensureVisible(find.text('Search here'));
    await _settle(tester);
    await tester.tap(find.text('Search here'));
    await _settle(tester);
    expect(session.searchLocation?.label, 'Springfield, Testshire');
  });

  testWidgets('when the phone finds the spot but never names it, the sheet stops waiting and offers it unnamed', (tester) async {
    final session = AppSession(locationService: _NeverNames());
    await _enterAsGuest(tester, session);
    await tester.pump();
    await tester.tap(find.byTooltip('Change location'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField).last, 'Sample Corner');
    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(find.text('Looking it up…'), findsOneWidget);
    await tester.pump(LocationService.nameTimeout);
    await _settle(tester);
    expect(find.text('Looking it up…'), findsNothing, reason: 'it gave up waiting for a name');
    expect(find.text('Your phone found a spot'), findsOneWidget);
    expect(session.searchLocation?.label, 'Near you', reason: 'nothing is set until "Search here"');
    await tester.ensureVisible(find.text('Search here'));
    await tester.tap(find.text('Search here'));
    await _settle(tester);
    expect(session.searchLocation?.latitude, 7);
    expect(session.searchLocation?.label, 'Sample Corner', reason: 'unnamed, so the typed words stay');
  });

  testWidgets('a match belongs to the words it was found for: editing them drops it, and a slow answer is ignored (TASK-UI-5)', (tester) async {
    final fake = FakeLocationService(const LocationResult.found(_nearby));
    final session = AppSession(locationService: fake);
    await _enterAsGuest(tester, session);
    await tester.pump();
    await tester.tap(find.byTooltip('Change location'));
    await _settle(tester);
    final field = find.byType(TextField).last;

    await tester.enterText(field, 'Springfield');
    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(find.text('Search here'), findsOneWidget);
    await tester.enterText(field, 'Springfield East');
    await _settle(tester);
    expect(find.text('Search here'), findsNothing, reason: 'the old match is not offered for new words');

    // A slow lookup whose words were changed meanwhile.
    await tester.enterText(field, 'Slowtown');
    await tester.tap(find.text('Find'));
    await tester.pump();
    expect(find.text('Looking it up…'), findsOneWidget);
    await tester.enterText(field, 'Springfield');
    await tester.pump();
    fake.slow.complete();
    await _settle(tester);
    expect(find.text('Search here'), findsNothing, reason: "Slowtown's answer is not shown for other words");
    expect(session.searchLocation?.label, 'Near you');
    expect(fake.lookUps, ['Springfield', 'Slowtown']);
  });

  test('a lookup that another account interrupts gives nothing to use (TASK-UI-5)', () async {
    final fake = FakeLocationService(const LocationResult.found(_nearby));
    final session = AppSession(locationService: fake);
    session.continueAsGuest();
    final finding = session.findTypedPlace('Slowtown');
    session.signOut();
    fake.slow.complete();
    expect(await finding, isNull);
    expect(session.searchLocation, isNull);
  });

  test('describing a match: a short name for the chip, the full address to confirm', () {
    const full = (street: '1 Example Street', neighborhood: 'Old Town', city: 'Exampleville', region: 'Testshire', country: 'Testland');
    expect(
      describeMatch(full, typed: '1 example street'),
      (label: '1 Example Street, Exampleville', address: '1 Example Street, Old Town, Exampleville, Testshire, Testland', near: null),
      reason: 'an address was typed (it has a number): the street leads',
    );
    expect(
      describeMatch(full, typed: 'exampleville'),
      (label: 'Exampleville, Testshire', address: 'Old Town, Exampleville, Testshire, Testland', near: '1 Example Street'),
      reason: 'a city was typed: the street is not its name (the phone names one for any point) but is still given, '
          'and the next part up tells two cities apart',
    );
    expect(
      describeMatch(
        (street: '5 Other Road', neighborhood: 'Old Town', city: 'Exampleville', region: 'Testshire', country: 'Testland'),
        typed: 'sample street',
      ),
      (label: 'Exampleville, Testshire', address: 'Old Town, Exampleville, Testshire, Testland', near: '5 Other Road'),
      reason: 'a street typed without a number: the other street the phone picked can be seen',
    );
    expect(
      describeMatch((street: 'Sample Street', neighborhood: null, city: ' ', region: null, country: null), typed: 'sample street'),
      (label: 'Sample Street', address: 'Sample Street', near: null),
      reason: 'only a street is known: it is the name',
    );
    expect(
      describeMatch(full, typed: 'old town exampleville'),
      (label: 'Old Town, Exampleville', address: 'Old Town, Exampleville, Testshire, Testland', near: '1 Example Street'),
      reason: 'a neighbourhood leads only when it was typed',
    );
    expect(
      describeMatch((street: ' ', neighborhood: 'Springfield', city: 'springfield', region: null, country: 'Testland'), typed: 'springfield'),
      (label: 'Springfield, Testland', address: 'Springfield, Testland', near: null),
      reason: 'blank and repeated parts are left out',
    );
    expect(
      describeMatch((street: null, neighborhood: 'Old Town', city: null, region: null, country: null), typed: 'sample corner'),
      (label: 'Old Town', address: 'Old Town', near: null),
      reason: 'only a neighbourhood is known, and it was not typed: it is still the name, never an empty one',
    );
    expect(describeMatch((street: null, neighborhood: '', city: null, region: null, country: null), typed: 'x'), isNull);
  });

  testWidgets('an unknown typed place keeps no location and says so', (tester) async {
    final fake = FakeLocationService(const LocationResult.failed(LocationProblem.failed));
    final session = AppSession(locationService: fake);

    await _enterAsGuest(tester, session);
    await tester.pump();

    await tester.tap(find.byTooltip('Change location'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField).last, 'Nowhere Lane');
    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(find.text('Search here'), findsNothing, reason: 'nothing to confirm');

    expect(session.searchLocation, isNull);
    final message = tester.widget<Text>(find.textContaining("Couldn't find that place"));
    expect(message.data, isNot(contains('Nowhere Lane')), reason: 'messages must not echo a typed address');
    expect(find.widgetWithText(TextField, 'Nowhere Lane'), findsOneWidget, reason: 'the words stay in the field to correct');
  });

  testWidgets('searching with no location asks for a place first', (tester) async {
    final fake = FakeLocationService(const LocationResult.failed(LocationProblem.denied));
    final session = AppSession(locationService: fake);

    await _enterAsGuest(tester, session);
    await tester.pump();

    await tester.enterText(find.byKey(const Key('craving-input')), 'ramen');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _settle(tester);

    expect(find.text('Where should I search?'), findsOneWidget);
  });

  testWidgets('a failed "Use my location" says so and keeps the typed place', (tester) async {
    final fake = FakeLocationService(const LocationResult.failed(LocationProblem.denied));
    final session = AppSession(locationService: fake);

    await _enterAsGuest(tester, session);
    await tester.pump();
    await session.useTypedPlace('1 Example Street');
    await _settle(tester);

    fake.deviceResult = const LocationResult.failed(LocationProblem.failed);
    await tester.tap(find.byTooltip('Change location'));
    await _settle(tester);
    await tester.tap(find.text('Use my location'));
    await _settle(tester);

    expect(session.searchLocation?.label, '1 Example Street');
    expect(find.textContaining('Still searching the place you set'), findsOneWidget);
    expect(find.textContaining('1 Example Street'), findsOneWidget, reason: 'only in the location bar');
  });

  test('a device lookup that finishes after sign out is dropped', () async {
    final pending = Completer<LocationResult>();
    final session = AppSession(locationService: _PendingLocationService(device: pending.future));
    session.continueAsGuest();

    final lookup = session.useDeviceLocation();
    expect(session.isLocating, isTrue);
    session.signOut();
    pending.complete(const LocationResult.found(_nearby));
    await lookup;

    expect(session.searchLocation, isNull);
    expect(session.isLocating, isFalse, reason: 'a later lookup must not be blocked');
  });

  test('a typed-place lookup that finishes after sign out is dropped', () async {
    final pending = Completer<SearchLocation?>();
    final session = AppSession(locationService: _PendingLocationService(typed: pending.future));
    session.continueAsGuest();

    final lookup = session.useTypedPlace('1 Example Street');
    session.signOut();
    pending.complete(const SearchLocation(latitude: 1, longitude: 2, label: '1 Example Street'));

    expect(await lookup, isFalse);
    expect(session.searchLocation, isNull);
  });

  test('a device lookup that finishes after a typed place keeps the typed place', () async {
    final gps = Completer<LocationResult>();
    final session = AppSession(
      locationService: _PendingLocationService(
        device: gps.future,
        typed: Future.value(const SearchLocation(latitude: 1, longitude: 2, label: '1 Example Street')),
      ),
    );
    session.continueAsGuest();

    final deviceLookup = session.useDeviceLocation();
    final typed = session.useTypedPlace('1 Example Street');
    expect(session.isLocating, isFalse);
    expect(await typed, isTrue);
    gps.complete(const LocationResult.found(_nearby));
    await deviceLookup;

    expect(session.searchLocation?.label, '1 Example Street');
  });

  test('a confirmed match is the newest choice: a device lookup that started meanwhile does not undo it', () async {
    final gps = Completer<LocationResult>();
    const found = SearchLocation(latitude: 5, longitude: 6, label: 'Springfield, Testshire');
    final session = AppSession(locationService: _PendingLocationService(device: gps.future, typed: Future.value(found)));
    session.continueAsGuest();

    // The sheet shows the match; a device lookup then starts on its own.
    final shown = await session.findTypedPlace('Springfield');
    expect(shown, same(found));
    final deviceLookup = session.useDeviceLocation();
    expect(session.isLocating, isTrue);
    // "Search here".
    session.useFoundPlace(shown!);
    expect(session.isLocating, isFalse);
    expect(session.searchLocation?.label, 'Springfield, Testshire');
    gps.complete(const LocationResult.found(_nearby));
    await deviceLookup;
    expect(session.searchLocation?.label, 'Springfield, Testshire', reason: 'the late device answer is dropped');
  });

  test('two typed places finishing in reverse order keep the newer one', () async {
    final first = Completer<SearchLocation?>();
    final second = Completer<SearchLocation?>();
    final calls = [first, second];
    final session = AppSession(locationService: _PendingLocationService(typedQueue: calls));
    session.continueAsGuest();

    final older = session.useTypedPlace('1 Example Street');
    final newer = session.useTypedPlace('2 Sample Road');
    second.complete(const SearchLocation(latitude: 3, longitude: 4, label: '2 Sample Road'));
    first.complete(const SearchLocation(latitude: 1, longitude: 2, label: '1 Example Street'));

    expect(await newer, isTrue);
    expect(await older, isFalse);
    expect(session.searchLocation?.label, '2 Sample Road');
  });

  test('a stale or vague last-known fix is not used as "Near you"', () {
    final now = DateTime(2026, 1, 1, 12);
    bool usable(Duration age, double accuracy) =>
        LocationService.cachedFixIsUsable(takenAt: now.subtract(age), accuracyMeters: accuracy, now: now);

    expect(usable(const Duration(minutes: 2), 50), isTrue);
    expect(usable(const Duration(hours: 3), 50), isFalse);
    expect(usable(const Duration(minutes: 2), 5000), isFalse);
  });

  test('sign out forgets the location', () async {
    final session = AppSession(
      locationService: FakeLocationService(const LocationResult.found(_nearby)),
    );
    session.continueAsGuest();
    await session.useDeviceLocation();
    expect(session.searchLocation, isNotNull);

    session.signOut();
    expect(session.searchLocation, isNull);
    expect(session.locationProblem, isNull);
  });
}

/// Lookups that finish only when the test says so.
class _PendingLocationService extends LocationService {
  _PendingLocationService({
    Future<LocationResult>? device,
    Future<SearchLocation?>? typed,
    List<Completer<SearchLocation?>>? typedQueue,
  }) : _device = device,
       _typed = typed,
       _typedQueue = typedQueue;

  final Future<LocationResult>? _device;
  final Future<SearchLocation?>? _typed;
  final List<Completer<SearchLocation?>>? _typedQueue;

  @override
  Future<LocationResult> current() => _device ?? Future.value(const LocationResult.failed(LocationProblem.failed));

  @override
  Future<SearchLocation?> lookUp(String place) {
    final queue = _typedQueue;
    if (queue != null && queue.isNotEmpty) return queue.removeAt(0).future;
    return _typed ?? Future.value(null);
  }
}
