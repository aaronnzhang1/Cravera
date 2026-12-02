// TASK-009b: saved places to search from (Home, Work, named), in the
// "Where should I search?" sheet and Profile. Fictional places and people
// only; the network, GPS, geocoder and database are faked.
import 'dart:async';

import 'package:cravera/core/session.dart';
import 'package:cravera/main.dart';
import 'package:cravera/services/craving_search.dart';
import 'package:cravera/services/location_service.dart';
import 'package:cravera/services/places_service.dart';
import 'package:cravera/services/saved_addresses_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'auth_test.dart' show FakeAuth;

const _nearby = SearchLocation(latitude: 10, longitude: 20, label: 'Near you', isDevice: true);

class _Phone extends LocationService {
  @override
  Future<LocationResult> current() async => const LocationResult.found(_nearby);

  @override
  Future<SearchLocation?> lookUp(String place) async => SearchLocation(latitude: 1, longitude: 2, label: place.trim());
}

class _Google extends PlacesService {
  _Google() : super(publishableKey: 'sb_publishable_test');
  final resolved = <String>[];
  bool resolveFails = false;

  @override
  Future<List<PlaceSuggestion>?> suggestPlaces(String input, {required String sessionToken, SearchLocation? near}) async =>
      const [PlaceSuggestion(placeId: 'fake-place-1', title: '1 Example Street', subtitle: 'Exampleville')];

  @override
  Future<({double latitude, double longitude, String? address})?> resolveSuggestion(String placeId, {required String sessionToken}) async {
    resolved.add(placeId);
    return resolveFails ? null : (latitude: 7.0, longitude: 8.0, address: '1 Example Street, Exampleville');
  }
}

/// An in-memory saved_addresses for one account, with its rules (one Home,
/// one Work, at most 10).
class FakeAddresses implements SavedAddressesService {
  final rows = <SavedAddress>[];
  Completer<void>? listGate;

  /// Holds a save's answer back (the row is already stored).
  Completer<void>? addGate;

  /// The row is stored, but the answer is lost on the way back.
  bool loseAddAnswer = false;

  /// The list can't be read (offline).
  bool listFails = false;

  /// The row is deleted, but the answer is lost on the way back.
  bool loseRemoveAnswer = false;
  int _ids = 0;

  @override
  Future<List<SavedAddress>?> list() async {
    if (listFails) return null;
    final snapshot = List.of(rows);
    await listGate?.future;
    return snapshot;
  }

  @override
  Future<(AddressOutcome, SavedAddress?)> add(AddressKind kind, String label, String placeId) async {
    if (kind != AddressKind.other && rows.any((r) => r.kind == kind)) return (AddressOutcome.taken, null);
    if (rows.length >= SavedAddress.maxAddresses) return (AddressOutcome.full, null);
    final row = SavedAddress(id: 'fake-address-${++_ids}', kind: kind, label: label.trim(), placeId: placeId);
    rows.add(row);
    await addGate?.future;
    if (loseAddAnswer) return (AddressOutcome.network, null);
    return (AddressOutcome.ok, row);
  }

  @override
  Future<AddressOutcome> remove(String id) async {
    rows.removeWhere((r) => r.id == id);
    return loseRemoveAnswer ? AddressOutcome.network : AddressOutcome.ok;
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<(AppSession, _Google, FakeAddresses, FakeAuth)> _open(WidgetTester tester, {bool signedIn = true, FakeAddresses? store}) async {
  final google = _Google();
  final addresses = store ?? FakeAddresses();
  final auth = FakeAuth();
  final session = AppSession(
    locationService: _Phone(),
    search: CravingSearch(places: google),
    auth: signedIn ? auth : null,
    addresses: addresses,
  );
  await tester.pumpWidget(MyApp(session: session));
  await tester.pump();
  if (signedIn) {
    await tester.enterText(find.widgetWithText(TextField, 'Email'), FakeAuth.knownEmail);
    await tester.enterText(find.widgetWithText(TextField, 'Password'), FakeAuth.knownPassword);
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
  } else {
    await tester.tap(find.text('Continue as guest'));
  }
  await _settle(tester);
  return (session, google, addresses, auth);
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Change location'));
  await _settle(tester);
}

Future<void> _pickExample(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField).last, 'Exam');
  await tester.pump(const Duration(milliseconds: 500));
  await _settle(tester);
  await tester.ensureVisible(find.text('1 Example Street'));
  await tester.tap(find.text('1 Example Street'));
  await _settle(tester);
}

void main() {
  testWidgets('a place Google matched saves as Home (place ID and name only), then is one tap away, looked up fresh', (tester) async {
    final (session, google, store, _) = await _open(tester);
    await _openSheet(tester);
    await _pickExample(tester);
    await tester.ensureVisible(find.text('Save this place'));
    await tester.tap(find.text('Save this place'));
    await _settle(tester);
    expect(find.textContaining('Only this name and Google'), findsOneWidget, reason: 'says what is kept');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await _settle(tester);
    expect(store.rows.single.kind, AddressKind.home);
    expect(store.rows.single.label, 'Home');
    expect(store.rows.single.placeId, 'fake-place-1');
    expect(find.text('Saved as Home.'), findsOneWidget);

    // Closed and opened again: Home is a chip; one tap searches there.
    await tester.tap(find.byTooltip('Close'));
    await _settle(tester);
    await _openSheet(tester);
    google.resolved.clear();
    await tester.tap(find.widgetWithText(ActionChip, 'Home'));
    await _settle(tester);
    expect(google.resolved, ['fake-place-1'], reason: 'its coordinates come fresh from Google');
    expect(session.searchLocation?.label, 'Home');
    expect(session.searchLocation?.latitude, 7);
    expect(find.text('Where should I search?'), findsNothing, reason: 'one tap: the sheet closes');
  });

  testWidgets('Home already saved: the dialog offers Work or a named place; a lookup that fails says so and sets nothing', (tester) async {
    final store = FakeAddresses()..rows.add(const SavedAddress(id: 'h', kind: AddressKind.home, label: 'Home', placeId: 'fake-home'));
    final (session, google, _, _) = await _open(tester, store: store);
    await _openSheet(tester);
    await _pickExample(tester);
    await tester.ensureVisible(find.text('Save this place'));
    await tester.tap(find.text('Save this place'));
    await _settle(tester);
    expect(find.text('Home (already saved)'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Work'), findsOneWidget, reason: 'Work is the first free choice');
    // Another place: Google's title here is a street address, and no address
    // text may be stored, so the name starts empty and Save waits for one.
    await tester.tap(find.text('Another place'));
    await _settle(tester);
    expect(find.widgetWithText(TextField, '1 Example Street'), findsNothing);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull);
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Gym');
    await tester.pump();
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNotNull);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);

    await tester.tap(find.byTooltip('Close'));
    await _settle(tester);
    await _openSheet(tester);
    google.resolveFails = true;
    final before = session.searchLocation;
    await tester.tap(find.widgetWithText(ActionChip, 'Home'));
    await _settle(tester);
    expect(find.text("Couldn't look up Home right now. Try again."), findsOneWidget);
    expect(session.searchLocation, before);
  });

  testWidgets('guests save nothing and see no saved places; a place the phone found (no place ID) cannot be saved', (tester) async {
    final (_, _, store, _) = await _open(tester, signedIn: false);
    await _openSheet(tester);
    await _pickExample(tester);
    expect(find.text('Save this place'), findsNothing);
    expect(store.rows, isEmpty);
  });

  testWidgets('remove a saved place in Profile', (tester) async {
    final store = FakeAddresses()
      ..rows.addAll(const [
        SavedAddress(id: 'w', kind: AddressKind.work, label: 'Office', placeId: 'fake-work'),
        SavedAddress(id: 'h', kind: AddressKind.home, label: 'Home', placeId: 'fake-home'),
      ]);
    final (session, _, _, _) = await _open(tester, store: store);
    expect(session.savedAddresses.map((a) => a.label), ['Home', 'Office'], reason: 'Home first, then Work');
    await tester.tap(find.text('Profile'));
    await _settle(tester);
    await tester.ensureVisible(find.text('Places to search from'));
    expect(find.text('Home, Office'), findsOneWidget);
    // Clear of the floating nav bar.
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -250));
    await _settle(tester);
    await tester.tap(find.text('Places to search from'));
    await _settle(tester);
    await tester.tap(find.byTooltip('Remove Office'));
    await _settle(tester);
    expect(store.rows.map((r) => r.label), ['Home']);
    expect(session.savedAddresses.map((a) => a.label), ['Home']);
  });

  testWidgets('with all ten saved, on a small phone, the last one can still be removed', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = FakeAddresses()
      ..rows.addAll([for (var i = 1; i <= SavedAddress.maxAddresses; i++) SavedAddress(id: 'p$i', kind: AddressKind.other, label: 'Place $i', placeId: 'fake-$i')]);
    final (session, _, _, _) = await _open(tester, store: store);
    await tester.tap(find.text('Profile'));
    await _settle(tester);
    await tester.scrollUntilVisible(find.text('Places to search from'), 200, scrollable: find.byType(Scrollable).first);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -250));
    await _settle(tester);
    await tester.tap(find.text('Places to search from'));
    await _settle(tester);
    final last = find.byTooltip('Remove Place 10');
    // Built a little past the sheet's edge, so scrolled to, then fully in view.
    await tester.scrollUntilVisible(last, 100, scrollable: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)));
    await tester.ensureVisible(last);
    await _settle(tester);
    await tester.tap(last);
    await _settle(tester);
    expect(store.rows, hasLength(SavedAddress.maxAddresses - 1));
    expect(session.savedAddresses.map((a) => a.label), isNot(contains('Place 10')));
  });

  test('a save is not undone by an older list answer that arrives after it', () async {
    final store = FakeAddresses();
    final session = AppSession(auth: FakeAuth(), addresses: store);
    store.listGate = Completer<void>();
    await session.signInWithEmail(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await pumpEventQueue();
    // The first list read saw an empty table; it answers only after the save.
    expect(await session.saveAddress(AddressKind.home, 'Home', 'fake-home'), AddressOutcome.ok);
    store.listGate!.complete();
    await pumpEventQueue();
    expect(session.savedAddresses.map((a) => a.label), ['Home']);
  });

  test('a list read that already has the new row does not show it twice', () async {
    final store = FakeAddresses();
    final session = AppSession(auth: FakeAuth(), addresses: store);
    store.listGate = Completer<void>();
    await session.signInWithEmail(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await pumpEventQueue();
    // The save is stored, but its answer waits; meanwhile the first list read
    // answers, is asked again, and the second read already has the row.
    store.addGate = Completer<void>();
    final saving = session.saveAddress(AddressKind.home, 'Home', 'fake-home');
    await pumpEventQueue();
    store.listGate!.complete();
    await pumpEventQueue();
    store.addGate!.complete();
    expect(await saving, AddressOutcome.ok);
    expect(session.savedAddresses.map((a) => a.label), ['Home']);
  });

  test('a save whose answer is lost still shows up, so it can be removed', () async {
    final store = FakeAddresses()..loseAddAnswer = true;
    final session = AppSession(auth: FakeAuth(), addresses: store);
    await session.signInWithEmail(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await pumpEventQueue();
    expect(await session.saveAddress(AddressKind.home, 'Home', 'fake-home'), AddressOutcome.network);
    await pumpEventQueue();
    expect(session.savedAddresses.map((a) => a.label), ['Home'], reason: 'the list is read again');
    // Trying again says Home is taken; the list still shows it, with Remove in Profile.
    store.loseAddAnswer = false;
    expect(await session.saveAddress(AddressKind.home, 'Home', 'fake-home'), AddressOutcome.taken);
    await pumpEventQueue();
    expect(session.savedAddresses.map((a) => a.label), ['Home']);
  });

  testWidgets('a list that could not be read says so in Profile; a tap reads it again, and a place can then be removed', (tester) async {
    final store = FakeAddresses()
      ..rows.add(const SavedAddress(id: 'h', kind: AddressKind.home, label: 'Home', placeId: 'fake-home'))
      ..listFails = true;
    final (session, _, _, _) = await _open(tester, store: store);
    expect(session.addressesLoadFailed, isTrue);
    await tester.tap(find.text('Profile'));
    await _settle(tester);
    await tester.ensureVisible(find.text('Places to search from'));
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -250));
    await _settle(tester);
    expect(find.text("Couldn't load your places. Tap to try again"), findsOneWidget);
    expect(find.text('None yet. Save one in the location sheet'), findsNothing, reason: 'a failed read is not an empty list');
    store.listFails = false; // back online
    await tester.tap(find.text('Places to search from'));
    await _settle(tester);
    expect(session.addressesLoadFailed, isFalse);
    expect(session.savedAddresses.map((a) => a.label), ['Home']);
    await tester.tap(find.text('Places to search from'));
    await _settle(tester);
    await tester.tap(find.byTooltip('Remove Home'));
    await _settle(tester);
    expect(store.rows, isEmpty);
  });

  test('a late save answer does not bring back a place removed meanwhile', () async {
    final store = FakeAddresses();
    final session = AppSession(auth: FakeAuth(), addresses: store);
    store.listGate = Completer<void>();
    await session.signInWithEmail(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await pumpEventQueue();
    // Stored, answer held back; a list read shows it, and it is removed.
    store.addGate = Completer<void>();
    final saving = session.saveAddress(AddressKind.home, 'Home', 'fake-home');
    await pumpEventQueue();
    store.listGate!.complete();
    await pumpEventQueue();
    final shown = session.savedAddresses.single;
    expect(await session.removeAddress(shown.id), AddressOutcome.ok);
    store.addGate!.complete();
    await saving;
    await pumpEventQueue();
    expect(session.savedAddresses, isEmpty);
  });

  test('nor after a removal whose answer was lost', () async {
    final store = FakeAddresses();
    final session = AppSession(auth: FakeAuth(), addresses: store);
    store.listGate = Completer<void>();
    await session.signInWithEmail(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await pumpEventQueue();
    store.addGate = Completer<void>();
    final saving = session.saveAddress(AddressKind.home, 'Home', 'fake-home');
    await pumpEventQueue();
    store.listGate!.complete();
    await pumpEventQueue();
    store.loseRemoveAnswer = true;
    expect(await session.removeAddress(session.savedAddresses.single.id), AddressOutcome.network);
    await pumpEventQueue(); // the recovery read: gone
    expect(session.savedAddresses, isEmpty);
    store.addGate!.complete();
    await saving;
    await pumpEventQueue();
    expect(session.savedAddresses, isEmpty);
  });

  testWidgets('the save dialog fits a small phone with the keyboard up', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _open(tester);
    await _openSheet(tester);
    await _pickExample(tester);
    await tester.ensureVisible(find.text('Save this place'));
    await tester.tap(find.text('Save this place'));
    await _settle(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.tap(find.text('Another place'));
    await _settle(tester);
    await tester.ensureVisible(find.widgetWithText(TextField, 'Name'));
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Gym');
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow');
  });

  test('another account never sees the previous one’s saved places, even from a late answer', () async {
    final store = FakeAddresses()..rows.add(const SavedAddress(id: 'h', kind: AddressKind.home, label: 'Home', placeId: 'fake-home'));
    final auth = FakeAuth();
    final session = AppSession(auth: auth, addresses: store);
    store.listGate = Completer<void>();
    await session.signInWithEmail(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await pumpEventQueue();
    // The list is still on its way when another account takes over (who has nothing saved).
    store.rows.clear();
    auth.switchTo('other-tester@example.test');
    store.listGate!.complete();
    await pumpEventQueue();
    expect(session.savedAddresses, isEmpty, reason: "the first person's answer is dropped");

    session.signOut();
    await pumpEventQueue();
    expect(session.savedAddresses, isEmpty);
  });
}
