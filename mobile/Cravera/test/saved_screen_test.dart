// Saved screen (TASK-004): each state, the full page from a row, closing on
// an account change, and the accessibility guidelines at 1x and 2x text.
// Fictional data only; no network.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cravera/core/session.dart';
import 'package:cravera/main.dart';
import 'package:cravera/models/place_details.dart';
import 'package:cravera/models/restaurant.dart' show PhotoAuthor;
import 'package:cravera/services/craving_search.dart';
import 'package:cravera/services/location_service.dart' show SearchLocation;
import 'package:cravera/services/place_viewer.dart';
import 'package:cravera/services/saved_hub.dart';
import 'package:cravera/services/saved_places_service.dart';
import 'package:cravera/widgets/place_details_section.dart';
import 'package:cravera/widgets/glass.dart' show Glass;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'auth_test.dart' show FakeAuth;
import 'craving_search_test.dart' show FakePlaces;
import 'support/fake_saved_places.dart';

/// Places answers for Saved: basics from a script, details per place.
class _Api extends FakePlaces {
  _Api() : super((_) => []);

  Completer<void>? basicsGate;
  bool basicsFail = false;
  int basicsCalls = 0;

  /// Replaces the basics below, when set.
  List<SavedBasics>? basicsAnswer;

  /// Answers hours requests ("Open now from your list"); each request's IDs are kept.
  List<SavedHours> Function(List<String> ids)? hoursAnswer;
  final hoursRequests = <List<String>>[];

  @override
  Future<List<SavedHours>?> savedHours({required String accessToken, required List<String> placeIds}) async {
    hoursRequests.add(placeIds);
    return hoursAnswer?.call(placeIds);
  }

  @override
  Future<List<SavedBasics>?> savedBasics({required String accessToken}) async {
    basicsCalls++;
    await basicsGate?.future;
    if (basicsFail) return null;
    return basicsAnswer ?? const [
      SavedBasics(placeId: 'p1', name: 'Test Noodle House', address: '1 Example St, Testville', city: 'Testville', latitude: 10, longitude: 20),
      SavedBasics(placeId: 'p2', name: 'Fictional Taqueria', address: '2 Sample Ave, Testburg', city: 'Testburg'),
      SavedBasics(placeId: 'gone', missing: true),
      SavedBasics(placeId: 'broken'),
    ];
  }
}

const _details = PlaceDetails(
  placeId: 'p1',
  editorialSummary: 'A fictional noodle shop for tests.',
  take: 'A cozy spot for a warm bowl.',
  takeIsAi: true,
  attributes: {'takeout': true},
  reviews: [PlaceReview(authorName: 'Test Reviewer', rating: 5, text: 'Lovely broth.')],
);

/// A real, all-black 8 x 8 PNG.
final _png = Uint8List.fromList(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAADElEQVR4nGNgGB4AAADIAAGtQHYiAAAAAElFTkSuQmCC'));

/// The full page's own list (not the note field's scroller).
final _page = find.descendant(of: find.byType(PlacePage), matching: find.byType(Scrollable)).first;

Future<void> _settle(WidgetTester tester) async {
  // Home's orb animates forever, so pumpAndSettle never finishes.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Opens Saved, signed in (with [rows]) or as a guest.
Future<(AppSession, FakeAuth, _Api, FakeSavedPlaces)> _openSaved(
  WidgetTester tester, {
  bool signedIn = true,
  List<SavedPlace> rows = const [],
  _Api? api,
  FakeSavedPlaces? store,
  Size size = const Size(412, 915),
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(412, 915);
  addTearDown(tester.view.reset);
  final places = api ?? _Api();
  final saved = store ?? (FakeSavedPlaces()..rows.addAll(rows));
  final auth = FakeAuth();
  final session = AppSession(
    search: CravingSearch(places: places),
    auth: signedIn ? auth : null,
    saved: SavedHub(service: saved, places: places, accessToken: () => 'fake-token'),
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
  await tester.tap(find.text('Saved'));
  await _settle(tester);
  if (textScale != 1 || size != const Size(412, 915)) {
    // After sign-in, which isn't what these tests check.
    tester.view.physicalSize = size;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _settle(tester);
  }
  return (session, auth, places, saved);
}

const _rows = [
  SavedPlace(placeId: 'p1', note: 'Try the spicy miso'),
  SavedPlace(placeId: 'p2'),
  SavedPlace(placeId: 'gone'),
  SavedPlace(placeId: 'broken'),
  SavedPlace(placeId: 'b1', status: SavedStatus.been),
];

Future<void> _meetsAll(WidgetTester tester) async {
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
  await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
  await expectLater(tester, meetsGuideline(textContrastGuideline));
}

void main() {
  testWidgets('a guest is asked to create an account', (tester) async {
    await _openSaved(tester, signedIn: false);
    expect(find.text('Create an account to save places'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Create account'), findsOneWidget);
  });

  testWidgets('empty: nothing saved yet', (tester) async {
    await _openSaved(tester);
    expect(find.text('Nothing saved yet'), findsOneWidget);
    await tester.tap(find.textContaining('Been ('));
    await _settle(tester);
    expect(find.text('No places marked as been'), findsOneWidget);
  });

  testWidgets('loading, then loaded: grouped by city, failed rows shown without hiding the rest', (tester) async {
    final api = _Api()..basicsGate = Completer<void>();
    await _openSaved(tester, rows: _rows, api: api);
    expect(find.text('Loading…'), findsWidgets, reason: 'names load fresh');

    api.basicsGate!.complete();
    await _settle(tester);
    expect(find.text('Testville'), findsOneWidget);
    expect(find.text('Testburg'), findsOneWidget);
    expect(find.text('Test Noodle House'), findsOneWidget);
    expect(find.text('Try the spicy miso'), findsOneWidget);
    expect(find.text('Fictional Taqueria'), findsOneWidget);
    expect(find.text('No longer on Google Maps'), findsOneWidget);
    expect(find.text("Couldn't load this place"), findsOneWidget);
    expect(find.text('Want to go (4)'), findsOneWidget);
    expect(find.text('Been (1)'), findsOneWidget);
    expect(api.basicsCalls, 1, reason: 'one request per open');
  });

  testWidgets('when the names fail to load, the rows stay with Try again', (tester) async {
    final api = _Api()..basicsFail = true;
    await _openSaved(tester, rows: _rows, api: api);
    expect(find.text("Couldn't load place names."), findsOneWidget);
    expect(find.text('Try the spicy miso'), findsOneWidget, reason: 'the person\'s own note still shows');
    api.basicsFail = false;
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await _settle(tester);
    expect(find.text('Test Noodle House'), findsOneWidget);
  });

  testWidgets('tapping a row opens the full page: details load then, with Saved\'s controls', (tester) async {
    final api = _Api();
    final gate = Completer<PlaceDetails?>();
    api.detailsAnswer = (_) => gate.future;
    await _openSaved(tester, rows: _rows, api: api);
    expect(api.detailRequests, isEmpty, reason: 'nothing loads before a place is opened');

    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    expect(api.detailRequests, ['p1']);
    expect(api.detailCravings, [null], reason: 'no craving from Saved');
    expect(find.text('Cravera is reading up on this place…'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Your note'), findsOneWidget);

    gate.complete(_details);
    await _settle(tester);
    expect(find.text("Cravera's take"), findsOneWidget);
    expect(find.text('A cozy spot for a warm bowl.'), findsOneWidget);
    expect(find.text('A fictional noodle shop for tests.'), findsOneWidget);
    expect(find.text('Want to go'), findsWidgets);

    await tester.tap(find.byTooltip('Close'));
    await _settle(tester);
    expect(find.text("Cravera's take"), findsNothing);
  });

  testWidgets('a failed details load offers Try again; Saved\'s controls still work', (tester) async {
    final api = _Api();
    PlaceDetails? answer;
    api.detailsAnswer = (_) => answer;
    final (session, _, _, store) = await _openSaved(tester, rows: _rows, api: api);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    expect(find.text("Couldn't load more about this place."), findsOneWidget);

    await tester.tap(find.text('Been').last);
    await _settle(tester);
    expect(store.rows.firstWhere((r) => r.placeId == 'p1').status, SavedStatus.been);
    expect(find.text('Saved.'), findsOneWidget);

    answer = _details;
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await _settle(tester);
    expect(find.text("Cravera's take"), findsOneWidget);
    expect(api.detailRequests, ['p1', 'p1']);
    expect(session.saved.byStatus(SavedStatus.been).map((p) => p.placeId), contains('p1'));
  });

  testWidgets('your rating: stars on a place you have been to, labelled as yours, with the date; none on a want-to-go place (TASK-011)', (tester) async {
    final handle = tester.ensureSemantics();
    final api = _Api()..detailsAnswer = (_) => _details;
    final (session, _, _, store) = await _openSaved(
      tester,
      rows: [const SavedPlace(placeId: 'p2'), SavedPlace(placeId: 'p1', status: SavedStatus.been, beenAt: DateTime.utc(2026, 12, 1, 12), revision: 2)],
      api: api,
    );
    // A want-to-go place has no rating to give.
    await tester.tap(find.text('Fictional Taqueria'));
    await _settle(tester);
    expect(find.textContaining('Your rating'), findsNothing);
    expect(find.byTooltip('Rate 4 stars'), findsNothing);
    await tester.tap(find.byTooltip('Close'));
    await _settle(tester);

    await tester.tap(find.text('Been (1)'));
    await _settle(tester);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    expect(find.text('Your rating · tap a star'), findsOneWidget);
    expect(find.bySemanticsLabel('Your rating: not rated yet'), findsOneWidget);
    expect(find.text('Marked as been on Dec 1, 2026'), findsOneWidget);
    expect(find.byIcon(Icons.star_outline_rounded), findsNWidgets(5));
    // Each star is a button of the minimum size.
    expect(tester.getSize(find.byTooltip('Rate 1 star')), const Size(48, 48));

    await tester.tap(find.byTooltip('Rate 4 stars'));
    await _settle(tester);
    expect(store.rows.firstWhere((r) => r.placeId == 'p1').rating, 4);
    expect(session.saved.items.firstWhere((p) => p.placeId == 'p1').rating, 4);
    // In the sheet (the Been card behind it now shows the same rating).
    Finder inSheet(Finder f) => find.descendant(of: find.byType(BottomSheet), matching: f);
    expect(inSheet(find.text('Your rating')), findsOneWidget);
    expect(inSheet(find.bySemanticsLabel('Your rating: 4 out of 5')), findsOneWidget);
    expect(inSheet(find.byIcon(Icons.star_rounded)), findsNWidgets(4));
    expect(inSheet(find.byIcon(Icons.star_outline_rounded)), findsNWidgets(1));
    expect(find.text('Saved.'), findsOneWidget);

    // Tapping the star you gave takes the rating away.
    await tester.tap(find.byTooltip('Remove your rating'));
    await _settle(tester);
    expect(store.rows.firstWhere((r) => r.placeId == 'p1').rating, isNull);
    expect(inSheet(find.byIcon(Icons.star_outline_rounded)), findsNWidgets(5));
    handle.dispose();
  });

  testWidgets('a note draft never overwrites a note changed elsewhere unseen; an untouched field shows the newer note (TASK-011)', (tester) async {
    final api = _Api()..detailsAnswer = (_) => _details;
    final (session, _, _, store) = await _openSaved(
      tester,
      rows: [SavedPlace(placeId: 'p1', rowId: 'r1', status: SavedStatus.been, note: 'Old note', beenAt: DateTime.utc(2026, 12, 1, 12), revision: 1)],
      api: api,
    );
    await tester.tap(find.text('Been (1)'));
    await _settle(tester);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    Future<void> changedElsewhere(String note, {bool reread = true}) async {
      store.rows[0] = store.rows[0].copyWith(note: note, revision: store.rows[0].revision + 1);
      if (reread) await session.saved.load();
      await _settle(tester);
    }

    // Untouched: the field follows the stored note.
    await changedElsewhere('Newer note');
    expect(find.widgetWithText(TextField, 'Newer note'), findsOneWidget);

    // A draft in progress is kept, and the stored note is shown before any save.
    await tester.enterText(find.byType(TextField), 'My draft');
    await changedElsewhere('From the other phone');
    expect(find.widgetWithText(TextField, 'My draft'), findsOneWidget);
    expect(find.textContaining('changed on another device to: “From the other phone”'), findsOneWidget);
    // A plain Save note asks first, showing the other note; nothing is sent yet.
    await tester.tap(find.text('Save note'));
    await _settle(tester);
    expect(find.text('Replace the note saved elsewhere?'), findsOneWidget);
    expect(find.text('Saved on another device: “From the other phone”'), findsOneWidget);
    expect(store.rows.single.note, 'From the other phone');
    await tester.tap(find.text('Replace'));
    await _settle(tester);
    expect(store.rows.single.note, 'My draft', reason: 'replaced knowingly');
    expect(find.textContaining('on another device'), findsNothing);

    // Changed elsewhere and not yet read here: the save changes nothing.
    await tester.enterText(find.byType(TextField), 'Second draft');
    await changedElsewhere('Third, from elsewhere', reread: false);
    await tester.tap(find.text('Save note'));
    await _settle(tester);
    expect(store.rows.single.note, 'Third, from elsewhere', reason: 'the stale draft changed nothing');
    expect(find.widgetWithText(TextField, 'Second draft'), findsOneWidget, reason: 'the draft is kept');
    expect(find.textContaining('changed on another device to: “Third, from elsewhere”'), findsOneWidget);

    // Keeping the other note puts it in the field; nothing is sent.
    await tester.tap(find.text('Save note'));
    await _settle(tester);
    await tester.tap(find.text('Keep that note'));
    await _settle(tester);
    expect(find.widgetWithText(TextField, 'Third, from elsewhere'), findsOneWidget);
    expect(store.rows.single.note, 'Third, from elsewhere');
    expect(find.textContaining('on another device'), findsNothing);
  });

  testWidgets('a draft typed before the first newer row arrives: the conflict shows before the draft can replace it (TASK-011)', (tester) async {
    // Details still loading, so the newer row is the sheet's first rebuild.
    final gate = Completer<PlaceDetails?>();
    final api = _Api()..detailsAnswer = (_) => gate.future;
    final (session, _, _, store) = await _openSaved(
      tester,
      rows: [const SavedPlace(placeId: 'p1', rowId: 'r1', note: 'Old note', revision: 1)],
      api: api,
    );
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), 'My draft');

    // The first refresh this sheet sees brings a note from another phone.
    store.rows[0] = store.rows[0].copyWith(note: 'From the other phone', revision: 2);
    await session.saved.load();
    await _settle(tester);
    expect(find.widgetWithText(TextField, 'My draft'), findsOneWidget);
    expect(find.textContaining('changed on another device to: “From the other phone”'), findsOneWidget);
    // A plain save can't replace it unseen: it asks first.
    await tester.tap(find.text('Save note'));
    await _settle(tester);
    expect(find.text('Replace the note saved elsewhere?'), findsOneWidget);
    expect(store.rows.single.note, 'From the other phone');

    // A third note arrives while the dialog is open: Keep that note doesn't
    // bring back the one the dialog showed; the draft stays, with the newest.
    // Tapped before the sheet has rebuilt with it.
    store.rows[0] = store.rows[0].copyWith(note: 'Third note', revision: 3);
    await session.saved.load();
    await tester.tap(find.text('Keep that note'));
    await _settle(tester);
    expect(find.widgetWithText(TextField, 'My draft'), findsOneWidget);
    expect(find.textContaining('changed on another device to: “Third note”'), findsOneWidget);
    expect(find.text('That note changed again. Check it above, then save.'), findsOneWidget);
    expect(store.rows.single.note, 'Third note');
  });

  group('Saved v2 (TASK-011 PR 2)', () {
    DetailPhoto photoOf(String id) => DetailPhoto(name: 'places/$id/photos/a', authors: const [PhotoAuthor(name: 'Test Author')]);
    List<SavedBasics> basics() => [
          SavedBasics(placeId: 'w1', name: 'Test Noodle House', city: 'Testville', latitude: 10, longitude: 20.1, cuisine: 'Ramen Restaurant', photo: photoOf('w1')),
          SavedBasics(placeId: 'w2', name: 'Fictional Taqueria', city: 'Testburg', latitude: 10, longitude: 20.01, cuisine: 'Mexican Restaurant', photo: photoOf('w2')),
          SavedBasics(placeId: 'w3', name: 'Sample Dumplings', city: 'Testburg', cuisine: 'Dumpling Restaurant'),
          SavedBasics(placeId: 'b1', name: 'Example Pho', city: 'Testville', latitude: 10, longitude: 20, cuisine: 'Vietnamese Restaurant', photo: photoOf('b1')),
          SavedBasics(placeId: 'b2', name: 'Fictional Curry', city: 'Testburg', latitude: 10, longitude: 20, photo: photoOf('b2')),
        ];
    final rows = [
      const SavedPlace(placeId: 'w1', rowId: 'r1', revision: 1),
      const SavedPlace(placeId: 'w2', rowId: 'r2', revision: 1),
      const SavedPlace(placeId: 'w3', rowId: 'r3', revision: 1),
      SavedPlace(placeId: 'b1', rowId: 'r4', status: SavedStatus.been, beenAt: DateTime.utc(2026, 11, 1), revision: 2),
      SavedPlace(placeId: 'b2', rowId: 'r5', status: SavedStatus.been, rating: 4, note: 'Get the green curry', beenAt: DateTime.utc(2026, 11, 20), revision: 3),
    ];

    testWidgets('Want to go: counts, nearest first, city chips, search, no photos, and a one-tap Mark as been', (tester) async {
      final api = _Api()..basicsAnswer = basics();
      final (session, _, _, store) = await _openSaved(tester, rows: rows, api: api);
      expect(find.text('5 places · 2 cities'), findsOneWidget);
      // Without a location: stored order, no sort choice.
      expect(find.text('Nearest first'), findsNothing);

      session.useFoundPlace(const SearchLocation(latitude: 10, longitude: 20, label: 'Test spot'));
      await _settle(tester);
      expect(find.text('Nearest first'), findsOneWidget);
      final y = [for (final n in ['Fictional Taqueria', 'Test Noodle House', 'Sample Dumplings']) tester.getTopLeft(find.text(n)).dy];
      expect(y[0] < y[1] && y[1] < y[2], isTrue, reason: 'nearest first; no location last');
      expect(find.textContaining('Ramen Restaurant · '), findsOneWidget, reason: 'cuisine and distance');
      expect(find.text('Dumpling Restaurant · Testburg'), findsOneWidget, reason: 'no location: the city');
      expect(api.photoRequests, isEmpty, reason: 'Want to go shows no photos (each is a paid call)');

      await tester.tap(find.widgetWithText(ChoiceChip, 'Testburg · 2'));
      await _settle(tester);
      expect(find.text('Test Noodle House'), findsNothing);
      expect(find.text('Fictional Taqueria'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
      await _settle(tester);

      await tester.tap(find.byTooltip('Search your saved places'));
      await _settle(tester);
      await tester.enterText(find.byType(TextField), 'dumpling');
      await _settle(tester);
      expect(find.text('Sample Dumplings'), findsOneWidget);
      expect(find.text('Fictional Taqueria'), findsNothing);
      await tester.tap(find.byTooltip('Close search'));
      await _settle(tester);

      await tester.tap(find.byTooltip('Mark Fictional Taqueria as been'));
      await _settle(tester);
      expect(store.rows.firstWhere((r) => r.placeId == 'w2').status, SavedStatus.been);
      expect(find.text('Fictional Taqueria moved to Been.'), findsOneWidget);
      expect(find.text('Been (3)'), findsOneWidget);
    });

    testWidgets('Been: totals, top rated first, photos only here and once each, credited; rate and Go again', (tester) async {
      final handle = tester.ensureSemantics();
      final api = _Api()
        ..basicsAnswer = basics()
        ..photo = (_) => _png;
      await _openSaved(tester, rows: rows, api: api);
      await tester.tap(find.text('Been (2)'));
      await _settle(tester);
      expect(find.bySemanticsLabel('2 places been'), findsOneWidget);
      expect(find.bySemanticsLabel('Your average rating: 4.0 out of 5'), findsOneWidget);
      expect(find.bySemanticsLabel('2 cities'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Fictional Curry')).dy < tester.getTopLeft(find.text('Example Pho')).dy, isTrue, reason: 'your top rated first');
      expect(find.bySemanticsLabel('Your rating: 4 out of 5'), findsOneWidget);
      expect(find.text('How was it? Tap to rate'), findsOneWidget);
      expect(find.textContaining('Get the green curry'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Go again'), findsNWidgets(2));
      expect(find.text('Photo: Test Author'), findsNWidgets(2), reason: 'each photo credits its author');
      expect(api.photoRequests.toSet(), {'places/b1/photos/a', 'places/b2/photos/a'});
      final asked = api.photoRequests.length;

      // Back and forth: kept while the app is open, never asked for again.
      await tester.tap(find.text('Want to go (3)'));
      await _settle(tester);
      await tester.tap(find.text('Been (2)'));
      await _settle(tester);
      expect(api.photoRequests, hasLength(asked));

      // Most recent first.
      await tester.tap(find.byTooltip('Sort: Your top rated'));
      await _settle(tester);
      await tester.tap(find.text('Most recent').last);
      await _settle(tester);
      expect(tester.getTopLeft(find.text('Fictional Curry')).dy < tester.getTopLeft(find.text('Example Pho')).dy, isTrue);

      // "How was it?" opens the place, where the stars are.
      await tester.tap(find.text('How was it? Tap to rate'));
      await _settle(tester);
      expect(find.text('Your rating · tap a star'), findsOneWidget);
      handle.dispose();
    });
  });

  testWidgets('a Been photo is asked for only once its card is on screen, not while it waits below (TASK-011 PR 2)', (tester) async {
    final ids = [for (var i = 1; i <= 6; i++) 'b$i'];
    final api = _Api()
      ..photo = ((_) => _png)
      ..basicsAnswer = [
        for (final id in ids)
          SavedBasics(
            placeId: id,
            name: 'Test Place $id',
            city: 'Testville',
            photo: DetailPhoto(name: 'places/$id/photos/a', authors: const [PhotoAuthor(name: 'Test Author')]),
          ),
      ];
    await _openSaved(tester, rows: [
      for (final (i, id) in ids.indexed)
        SavedPlace(placeId: id, rowId: 'r$id', status: SavedStatus.been, beenAt: DateTime.utc(2026, 11, 1 + i), revision: 1),
    ], api: api);
    await tester.tap(find.text('Been (6)'));
    await _settle(tester);
    // Most recent first is not the default: top rated, then most recent, so b6 is first and b1 last.
    expect(api.photoRequests, isNot(contains('places/b1/photos/a')), reason: 'the last card is below the screen');
    expect(api.photoRequests.length, lessThan(ids.length));
    // Every photo asked for is on a card that is on screen (a list also builds
    // cards just below it, which must not be charged for).
    final screen = Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
    for (final name in api.photoRequests) {
      final id = name.split('/')[1];
      final card = find.ancestor(of: find.text('Test Place $id', skipOffstage: false), matching: find.byType(Glass, skipOffstage: false)).first;
      expect(tester.getRect(card).overlaps(screen), isTrue, reason: '$id was asked for while off screen');
    }
    expect(
      [
        for (final id in ids)
          if (find.text('Test Place $id', skipOffstage: false).evaluate().isNotEmpty &&
              !tester.getRect(find.text('Test Place $id', skipOffstage: false)).overlaps(screen))
            id,
      ],
      isNotEmpty,
      reason: 'the test needs a card built below the screen',
    );

    await tester.scrollUntilVisible(find.text('Test Place b1'), 200, scrollable: find.byType(Scrollable).first);
    await _settle(tester);
    expect(api.photoRequests, contains('places/b1/photos/a'));
    expect(api.photoRequests.toSet(), hasLength(api.photoRequests.length), reason: 'each once');
  });

  testWidgets('a new sort that brings a card on screen loads its photo, without a scroll (TASK-011 PR 2)', (tester) async {
    final ids = [for (var i = 1; i <= 4; i++) 'b$i'];
    final api = _Api()
      ..photo = ((_) => _png)
      ..basicsAnswer = [
        for (final id in ids)
          SavedBasics(
            placeId: id,
            name: 'Test Place $id',
            city: 'Testville',
            photo: DetailPhoto(name: 'places/$id/photos/a', authors: const [PhotoAuthor(name: 'Test Author')]),
          ),
      ];
    // b1: not rated (last by your top rated) but marked as been most recently (first by most recent).
    await _openSaved(tester, rows: [
      for (final (i, id) in ids.indexed)
        SavedPlace(
          placeId: id,
          rowId: 'r$id',
          status: SavedStatus.been,
          rating: id == 'b1' ? null : 5,
          beenAt: id == 'b1' ? DateTime.utc(2026, 12, 1) : DateTime.utc(2026, 11, 1 + i),
          revision: 1,
        ),
    ], api: api);
    await tester.tap(find.text('Been (4)'));
    await _settle(tester);
    expect(api.photoRequests, isNot(contains('places/b1/photos/a')));
    // The case that matters: b1's card is already built, just below the screen.
    final screen = Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
    final b1 = find.text('Test Place b1', skipOffstage: false);
    expect(b1, findsOneWidget, reason: 'built in the area just below the screen');
    expect(tester.getRect(b1).overlaps(screen), isFalse);

    await tester.tap(find.byTooltip('Sort: Your top rated'));
    await _settle(tester);
    await tester.tap(find.text('Most recent').last);
    await _settle(tester);
    expect(api.photoRequests, contains('places/b1/photos/a'), reason: 'b1 is now first on screen');
  });

  testWidgets('another account sees nothing typed or chosen for the previous one (TASK-011 PR 2)', (tester) async {
    final api = _Api()
      ..basicsAnswer = const [
        SavedBasics(placeId: 'w1', name: 'Test Noodle House', city: 'Testville'),
        SavedBasics(placeId: 'w2', name: 'Fictional Taqueria', city: 'Testburg'),
      ];
    final store = FakeSavedPlaces()
      ..rows.addAll(const [
        SavedPlace(placeId: 'w1', rowId: 'r1', note: 'Private note from A', revision: 1),
        SavedPlace(placeId: 'w2', rowId: 'r2', revision: 1),
      ]);
    final (_, auth, _, _) = await _openSaved(tester, api: api, store: store);
    await tester.tap(find.byTooltip('Search your saved places'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), 'private note');
    await _settle(tester);
    expect(find.text('Fictional Taqueria'), findsNothing);

    // B has the same two places saved.
    store.rows
      ..clear()
      ..addAll(const [SavedPlace(placeId: 'w1', rowId: 'b1', revision: 1), SavedPlace(placeId: 'w2', rowId: 'b2', revision: 1)]);
    auth.switchTo('other-tester@example.test');
    await _settle(tester);
    expect(find.text('private note'), findsNothing, reason: "A's search words are gone");
    expect(find.byTooltip('Search your saved places'), findsOneWidget, reason: 'search is closed');
    expect(find.text('Fictional Taqueria'), findsOneWidget, reason: "B's list is not filtered by A's words, and B's names load");
    expect(find.text('Test Noodle House'), findsOneWidget);
  });

  testWidgets('Mark as been finishing after Saved was left says nothing on the next screen (TASK-011 PR 2)', (tester) async {
    final api = _Api()..basicsAnswer = const [SavedBasics(placeId: 'w1', name: 'Test Noodle House', city: 'Testville')];
    final store = _SlowUpdates()..rows.add(const SavedPlace(placeId: 'w1', rowId: 'r1', revision: 1));
    await _openSaved(tester, api: api, store: store);
    await tester.tap(find.byTooltip('Mark Test Noodle House as been'));
    await tester.pump();
    await tester.tap(find.text('Profile'));
    await _settle(tester);
    store.release();
    await _settle(tester);
    expect(store.rows.single.status, SavedStatus.been);
    expect(find.text('Test Noodle House moved to Been.'), findsNothing, reason: 'not on Profile');
  });

  testWidgets('Open now from your list: hours for the 3 nearest only, the nearest open one on a card, kept 15 minutes (TASK-011 PR 3)', (tester) async {
    final now = DateTime.now();
    final closes = now.add(const Duration(hours: 3));
    final local = '${closes.toIso8601String().substring(0, 10)}T22:00';
    final api = _Api()
      ..basicsAnswer = const [
        SavedBasics(placeId: 'w1', name: 'Test Noodle House', city: 'Testville', latitude: 10, longitude: 20.01, cuisine: 'Ramen Restaurant'),
        SavedBasics(placeId: 'w2', name: 'Fictional Taqueria', city: 'Testville', latitude: 10, longitude: 20.02, cuisine: 'Mexican Restaurant'),
        SavedBasics(placeId: 'w3', name: 'Sample Dumplings', city: 'Testville', latitude: 10, longitude: 20.03),
        SavedBasics(placeId: 'w4', name: 'Example Pho', city: 'Testville', latitude: 10, longitude: 20.5),
      ]
      ..hoursAnswer = ((ids) => [
            for (final id in ids)
              id == 'w2'
                  ? SavedHours(placeId: id, openNow: true, priceLevel: r'$', closesAt: closes.toUtc(), closesLocal: local, hoursDate: local.substring(0, 10))
                  : SavedHours(placeId: id, openNow: id == 'w3' ? null : false),
          ]);
    final (session, _, _, _) = await _openSaved(tester, rows: const [
      SavedPlace(placeId: 'w1', rowId: 'r1', revision: 1),
      SavedPlace(placeId: 'w2', rowId: 'r2', revision: 1),
      SavedPlace(placeId: 'w3', rowId: 'r3', revision: 1),
      SavedPlace(placeId: 'w4', rowId: 'r4', revision: 1),
    ], api: api);
    expect(api.hoursRequests, isEmpty, reason: 'no location, no hours');
    expect(find.text('Open now from your list'), findsNothing);

    session.useFoundPlace(const SearchLocation(latitude: 10, longitude: 20, label: 'Test spot'));
    await _settle(tester);
    expect(api.hoursRequests, [['w1', 'w2', 'w3']], reason: 'the 3 nearest, in one request');
    expect(find.text('Open now from your list'), findsOneWidget);
    final card = find.ancestor(of: find.text('Open now from your list'), matching: find.byType(Glass)).first;
    expect(find.descendant(of: card, matching: find.text('Fictional Taqueria')), findsOneWidget, reason: 'the nearest open one');
    expect(find.descendant(of: card, matching: find.textContaining(r'Mexican Restaurant · $ · ')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('Open until 10 PM')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text("Let's go")), findsOneWidget);
    expect(find.text('Closed now'), findsOneWidget, reason: 'w1; w3 Google said nothing; w4 not asked');

    // Back and forth: kept, not asked again.
    await tester.tap(find.text('Been (0)'));
    await _settle(tester);
    await tester.tap(find.text('Want to go (4)'));
    await _settle(tester);
    expect(api.hoursRequests, hasLength(1));

    // After 15 minutes they are asked for again.
    final at = session.saved.elapsed();
    session.saved.elapsed = () => at + const Duration(minutes: 16);
    await tester.tap(find.text('Been (0)'));
    await _settle(tester);
    await tester.tap(find.text('Want to go (4)'));
    await _settle(tester);
    expect(api.hoursRequests, hasLength(2));
  });

  group('Open now: failures and closing (TASK-011 PR 3, review round 1)', () {
    const basics = [
      SavedBasics(placeId: 'w1', name: 'Test Noodle House', city: 'Testville', latitude: 10, longitude: 20.01),
      SavedBasics(placeId: 'w2', name: 'Fictional Taqueria', city: 'Testville', latitude: 10, longitude: 20.02),
    ];
    const rows = [SavedPlace(placeId: 'w1', rowId: 'r1', revision: 1), SavedPlace(placeId: 'w2', rowId: 'r2', revision: 1)];
    const here = SearchLocation(latitude: 10, longitude: 20, label: 'Test spot');

    testWidgets('a failed hours request is not repeated by redraws; only after the wait', (tester) async {
      final api = _Api()..basicsAnswer = basics; // hoursAnswer unset: every hours request fails
      final (session, _, _, _) = await _openSaved(tester, rows: rows, api: api);
      var t = DateTime.now();
      final t0 = t;
      session.saved.elapsed = () => t.difference(t0);
      session.useFoundPlace(here);
      await _settle(tester);
      expect(api.hoursRequests, hasLength(1));
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('Been (0)'));
        await _settle(tester);
        await tester.tap(find.text('Want to go (2)'));
        await _settle(tester);
      }
      expect(api.hoursRequests, hasLength(1), reason: 'redraws do not ask again');
      expect(find.text('Open now from your list'), findsNothing);

      t = t.add(SavedHub.hoursRetryAfter + const Duration(seconds: 1));
      await tester.tap(find.text('Been (0)'));
      await _settle(tester);
      await tester.tap(find.text('Want to go (2)'));
      await _settle(tester);
      expect(api.hoursRequests, hasLength(2), reason: 'asked again after the wait');
    });

    testWidgets('expired hours whose refresh fails do not keep the screen redrawing; it asks again after the wait', (tester) async {
      var t = DateTime.now();
      var fail = false;
      final api = _Api()
        ..basicsAnswer = basics
        ..hoursAnswer = ((ids) => fail ? const [] : [for (final id in ids) SavedHours(placeId: id, openNow: false)]);
      final (session, _, _, _) = await _openSaved(tester, rows: rows, api: api);
      final t0 = t;
      var builds = 0; // the screen reads the clock on every build (several times)
      session.saved.elapsed = () {
        builds++;
        return t.difference(t0);
      };
      session.useFoundPlace(here);
      await _settle(tester);
      expect(api.hoursRequests, hasLength(1));

      // The hours go stale while the screen is left alone; the refresh fails.
      fail = true;
      t = t.add(SavedHub.hoursFresh + const Duration(seconds: 1));
      await tester.pump(SavedHub.hoursFresh + const Duration(seconds: 2));
      await _settle(tester);
      expect(api.hoursRequests, hasLength(2), reason: 'refreshed once on its own');
      // Left alone for a while: the screen does not keep rebuilding.
      final before = builds;
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(builds - before, lessThan(20), reason: 'no redraw loop');

      // The wait ends with the screen still alone: asked again, once.
      fail = false;
      t = t.add(SavedHub.hoursRetryAfter + const Duration(seconds: 1));
      await tester.pump(SavedHub.hoursRetryAfter + const Duration(seconds: 2));
      await _settle(tester);
      expect(api.hoursRequests, hasLength(3));
    });

    testWidgets('a slow phone clock does not keep the card past closing: the server’s clock decides', (tester) async {
      final real = DateTime.now();
      var t = real.subtract(const Duration(minutes: 5)); // the phone is 5 minutes slow
      final closes = real.add(const Duration(minutes: 1));
      final api = _Api()
        ..basicsAnswer = basics
        ..hoursAnswer = ((ids) => [
              for (final id in ids)
                SavedHours(placeId: id, openNow: id == 'w2', closesAt: id == 'w2' ? closes.toUtc() : null, serverTime: real.toUtc()),
            ]);
      final (session, _, _, _) = await _openSaved(tester, rows: rows, api: api);
      final t0 = t;
      session.saved.elapsed = () => t.difference(t0);
      session.useFoundPlace(here);
      await _settle(tester);
      expect(find.text('Open now from your list'), findsOneWidget);

      // Two real minutes later (closed one minute ago); the phone still reads 3 minutes before closing.
      t = t.add(const Duration(minutes: 2));
      await tester.pump(const Duration(minutes: 2));
      await _settle(tester);
      expect(find.text('Open now from your list'), findsNothing);
    });

    testWidgets('an answer that arrives after closing never shows the card (the trip counts)', (tester) async {
      var t = DateTime.now();
      final t0 = t;
      final closes = t.add(const Duration(minutes: 1));
      final api = _Api()
        ..basicsAnswer = basics
        ..hoursAnswer = ((ids) {
          // Stamped 30 seconds into a two-minute trip: it lands after closing.
          final stamped = t.add(const Duration(seconds: 30));
          t = t.add(const Duration(minutes: 2));
          return [
            for (final id in ids)
              SavedHours(placeId: id, openNow: id == 'w2', closesAt: id == 'w2' ? closes.toUtc() : null, serverTime: stamped.toUtc()),
          ];
        });
      final (session, _, _, _) = await _openSaved(tester, rows: rows, api: api);
      session.saved.elapsed = () => t.difference(t0);
      session.useFoundPlace(here);
      await _settle(tester);
      expect(api.hoursRequests, hasLength(1));
      expect(find.text('Open now from your list'), findsNothing);
    });

    testWidgets('the card fits a 320 dp phone at 2x text', (tester) async {
      final api = _Api()
        ..basicsAnswer = basics
        ..hoursAnswer = ((ids) => [
              for (final id in ids)
                SavedHours(placeId: id, openNow: id == 'w2', closesAt: id == 'w2' ? DateTime.now().add(const Duration(hours: 2)).toUtc() : null),
            ]);
      final (session, _, _, _) = await _openSaved(tester, rows: rows, api: api, size: const Size(320, 568), textScale: 2);
      session.useFoundPlace(here);
      await _settle(tester);
      expect(find.text('Open now from your list'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no overflow');
    });

    testWidgets('the card goes at closing time with the screen left alone', (tester) async {
      var t = DateTime.now();
      final closes = t.add(const Duration(minutes: 1));
      final api = _Api()
        ..basicsAnswer = basics
        ..hoursAnswer = ((ids) => [
              for (final id in ids)
                SavedHours(placeId: id, openNow: id == 'w2', closesAt: id == 'w2' ? closes.toUtc() : null, serverTime: t.toUtc()),
            ]);
      final (session, _, _, _) = await _openSaved(tester, rows: rows, api: api);
      final t0 = t;
      session.saved.elapsed = () => t.difference(t0);
      session.useFoundPlace(here);
      await _settle(tester);
      expect(find.text('Open now from your list'), findsOneWidget);

      // Nothing is touched; the closing time passes.
      t = t.add(const Duration(minutes: 2));
      await tester.pump(const Duration(minutes: 2));
      await _settle(tester);
      expect(find.text('Open now from your list'), findsNothing);
      expect(find.text('Closed now'), findsNWidgets(2));
    });
  });

  testWidgets('the city chips stay while a city is chosen, so All stays in reach (TASK-011 PR 2)', (tester) async {
    final api = _Api()
      ..basicsAnswer = const [
        SavedBasics(placeId: 'w1', name: 'Test Noodle House', city: 'Testville'),
        SavedBasics(placeId: 'w2', name: 'Fictional Taqueria', city: 'Testburg'),
        SavedBasics(placeId: 'w3', name: 'Sample Dumplings'),
      ];
    final (session, _, _, store) = await _openSaved(tester, rows: const [
      SavedPlace(placeId: 'w1', rowId: 'r1', revision: 1),
      SavedPlace(placeId: 'w2', rowId: 'r2', revision: 1),
      SavedPlace(placeId: 'w3', rowId: 'r3', revision: 1),
    ], api: api);
    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Testburg · 1')); // the chips scroll sideways
    await tester.tap(find.widgetWithText(ChoiceChip, 'Testburg · 1'));
    await _settle(tester);
    expect(find.text('Sample Dumplings'), findsNothing);

    // Testville's only place is marked as been elsewhere: one city is left, still chosen.
    store.rows[0] = store.rows[0].copyWith(status: SavedStatus.been, beenAt: DateTime.utc(2026, 12, 1), revision: 2);
    await session.saved.load();
    await _settle(tester);
    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'All'));
    await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
    await _settle(tester);
    expect(find.text('Sample Dumplings'), findsOneWidget);
  });

  testWidgets('moving a rated place back to Want to go asks first, since the rating goes with it (TASK-011)', (tester) async {
    final api = _Api()..detailsAnswer = (_) => _details;
    final (_, _, _, store) = await _openSaved(
      tester,
      rows: [SavedPlace(placeId: 'p1', status: SavedStatus.been, rating: 5, beenAt: DateTime.utc(2026, 12, 1, 12), revision: 2)],
      api: api,
    );
    await tester.tap(find.text('Been (1)'));
    await _settle(tester);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);

    await tester.tap(find.text('Want to go').last);
    await _settle(tester);
    expect(find.text('Your rating for this place will be removed.'), findsOneWidget);
    await tester.tap(find.text('Keep as Been'));
    await _settle(tester);
    expect((store.rows.single.status, store.rows.single.rating), (SavedStatus.been, 5), reason: 'nothing changed');

    await tester.tap(find.text('Want to go').last);
    await _settle(tester);
    await tester.tap(find.text('Move back'));
    await _settle(tester);
    expect((store.rows.single.status, store.rows.single.rating, store.rows.single.beenAt), (SavedStatus.wantToGo, null, null));
    expect(find.textContaining('Your rating'), findsNothing);
  });

  testWidgets('removing from the full page closes it and deletes the row', (tester) async {
    final api = _Api()..detailsAnswer = (_) => _details;
    final (_, _, _, store) = await _openSaved(tester, rows: _rows, api: api);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    await tester.scrollUntilVisible(find.text('Remove from Saved'), 200, scrollable: _page);
    await tester.tap(find.text('Remove from Saved'));
    await _settle(tester);
    expect(store.rows.any((r) => r.placeId == 'p1'), isFalse);
    expect(find.text("Cravera's take"), findsNothing);
    expect(find.text('Test Noodle House'), findsNothing);
  });

  testWidgets('another account signing in closes the open page and clears Saved', (tester) async {
    final api = _Api()..detailsAnswer = (_) => _details;
    final store = FakeSavedPlaces()..rows.addAll(_rows);
    final (session, auth, _, _) = await _openSaved(tester, api: api, store: store);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    expect(find.text("Cravera's take"), findsOneWidget);

    store.rows.clear(); // the other account has nothing saved
    auth.switchTo('other-tester@example.test');
    await _settle(tester);
    expect(find.text("Cravera's take"), findsNothing, reason: 'the previous person\'s page is closed');
    expect(find.text('Test Noodle House'), findsNothing);
    expect(session.saved.items, isEmpty);
  });

  testWidgets('while the page animates away after an account switch, it shows nothing of either account', (tester) async {
    final api = _Api()..detailsAnswer = (_) => _details;
    final store = FakeSavedPlaces()..rows.add(const SavedPlace(placeId: 'p1', note: 'Note from A'));
    final (_, auth, _, _) = await _openSaved(tester, api: api, store: store);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    expect(find.widgetWithText(TextField, 'Note from A'), findsOneWidget);

    // B saved the same place, with their own note; B's list answers at once.
    store.rows
      ..clear()
      ..add(const SavedPlace(placeId: 'p1', note: 'Note from B'));
    auth.switchTo('other-tester@example.test');
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      expect(find.widgetWithText(TextField, 'Note from A'), findsNothing, reason: 'frame $i: no stale draft');
      expect(find.byType(PlacePage), findsNothing, reason: 'frame $i: no page content');
    }
  });

  testWidgets('an account switch right after the tap loads nothing and shows neither account', (tester) async {
    final api = _Api()..detailsAnswer = (_) => _details;
    final store = FakeSavedPlaces()..rows.add(const SavedPlace(placeId: 'p1', note: 'Note from A'));
    final (_, auth, _, _) = await _openSaved(tester, api: api, store: store);
    await tester.tap(find.text('Test Noodle House')); // the sheet is pushed, not built yet
    store.rows
      ..clear()
      ..add(const SavedPlace(placeId: 'p1', note: 'Note from B'));
    auth.switchTo('other-tester@example.test');
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      expect(find.widgetWithText(TextField, 'Note from A'), findsNothing, reason: 'frame $i');
      expect(find.widgetWithText(TextField, 'Note from B'), findsNothing, reason: 'frame $i');
    }
    expect(api.detailRequests, isEmpty, reason: 'no request for a place the new account did not open');
  });

  testWidgets('a row tapped after an account switch, before Saved redraws, opens and loads nothing', (tester) async {
    final api = _Api()..detailsAnswer = (_) => _details;
    final store = FakeSavedPlaces()..rows.addAll(_rows);
    final (_, auth, _, _) = await _openSaved(tester, api: api, store: store);
    // The callback as A's screen built it.
    final tap = tester.widget<InkWell>(find.ancestor(of: find.text('Test Noodle House'), matching: find.byType(InkWell)).first).onTap!;
    store.rows.clear(); // B has saved nothing
    auth.switchTo('other-tester@example.test');
    await tester.pump(Duration.zero);
    tap();
    await _settle(tester);
    expect(find.byType(PlacePage), findsNothing);
    expect(api.detailRequests, isEmpty);
  });

  testWidgets('details that answer after Close start no photo or avatar downloads', (tester) async {
    final api = _Api();
    final gate = Completer<PlaceDetails?>();
    api.detailsAnswer = (_) => gate.future;
    await _openSaved(tester, rows: _rows, api: api);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    await tester.tap(find.byTooltip('Close'));
    await tester.pump(const Duration(milliseconds: 10)); // the exit animation has started
    gate.complete(const PlaceDetails(
      placeId: 'p1',
      photos: [DetailPhoto(name: 'places/p1/photos/0', authors: [])],
      reviews: [PlaceReview(authorName: 'Test Reviewer', authorPhotoUri: 'https://lh3.googleusercontent.com/fake', text: 'Fine.')],
    ));
    await _settle(tester);
    expect(api.photoRequests, isEmpty);
    expect(api.avatarRequests, isEmpty);
  });

  testWidgets('a removal that answers after Close closes nothing else', (tester) async {
    final api = _Api()..detailsAnswer = (_) => _details;
    final store = FakeSavedPlaces()
      ..rows.addAll(_rows)
      ..removeGate = Completer<void>();
    await _openSaved(tester, api: api, store: store);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    await tester.scrollUntilVisible(find.text('Remove from Saved'), 200, scrollable: _page);
    await tester.tap(find.text('Remove from Saved'));
    await tester.pump();
    await tester.binding.handlePopRoute(); // Back closes the sheet
    await tester.pump(const Duration(milliseconds: 10)); // the exit animation has started
    store.removeGate!.complete();
    await _settle(tester);
    expect(find.text('Want to go (3)'), findsOneWidget, reason: 'Saved is still open, without the removed place');
    expect(find.text('Fictional Taqueria'), findsOneWidget);
  });

  testWidgets('a note draft survives scrolling through the details', (tester) async {
    final api = _Api()
      ..detailsAnswer = (_) => PlaceDetails(
            placeId: 'p1',
            reviews: [for (var i = 0; i < 12; i++) PlaceReview(authorName: 'Reviewer $i', text: 'A long fictional review. ' * 8)],
          );
    await _openSaved(tester, rows: _rows, api: api);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Try the spicy miso'), 'Unsaved draft');
    FocusManager.instance.primaryFocus?.unfocus();
    await _settle(tester);
    await tester.scrollUntilVisible(find.text('Reviewer 11'), 400, scrollable: _page);
    await _settle(tester);
    expect(find.text('Your note'), findsNothing, reason: 'the controls are scrolled out of the list');
    await tester.scrollUntilVisible(find.text('Your note'), -400, scrollable: _page);
    await _settle(tester);
    expect(find.widgetWithText(TextField, 'Unsaved draft'), findsOneWidget);
  });

  testWidgets('a note draft survives the address arriving late', (tester) async {
    final api = _Api()
      ..basicsGate = Completer<void>()
      ..detailsAnswer = (_) => _details;
    await _openSaved(tester, rows: const [SavedPlace(placeId: 'p1', note: 'Old note')], api: api);
    await tester.tap(find.text('Loading…').last); // the row, before its name arrives
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Old note'), 'Unsaved draft');
    await tester.pump();
    api.basicsGate!.complete();
    await _settle(tester);
    expect(find.text('1 Example St, Testville'), findsWidgets, reason: 'the address arrived');
    expect(find.widgetWithText(TextField, 'Unsaved draft'), findsOneWidget);
  });

  for (final loaded in [false, true]) {
    testWidgets('with the keyboard up, the note field stays above it (details ${loaded ? 'loaded' : 'pending'}, short phone, 2x text)', (tester) async {
      final api = _Api();
      final gate = Completer<PlaceDetails?>();
      api.detailsAnswer = (_) => loaded ? _details : gate.future;
      await _openSaved(tester, rows: _rows, api: api, size: const Size(320, 568), textScale: 2);
      // The list builds rows as they come near the screen: scroll to it first.
      await tester.scrollUntilVisible(find.text('Test Noodle House'), 100, scrollable: find.byType(Scrollable).first);
      await tester.runAsync(() => Scrollable.ensureVisible(tester.element(find.text('Test Noodle House')), alignment: 0.3));
      await _settle(tester);
      await tester.tap(find.text('Test Noodle House'));
      await _settle(tester);
      const keyboard = 260.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.resetViewInsets);
      final field = find.widgetWithText(TextField, 'Try the spicy miso');
      await tester.showKeyboard(field);
      await _settle(tester);
      final visibleBottom = 568 - keyboard;
      final input = find.descendant(of: field, matching: find.byType(EditableText));
      expect(tester.getRect(input).bottom, lessThanOrEqualTo(visibleBottom), reason: 'the text being typed is above the keyboard');
      if (!gate.isCompleted) gate.complete(null);
    });
  }

  for (final (broken, scale) in [(false, 1.0), (true, 1.0), (false, 2.0)]) {
    testWidgets('a photo that ${broken ? 'is not a readable image' : 'failed to load'} offers Try again, which shows it (${scale}x text)', (tester) async {
      final api = _Api()
        ..detailsAnswer = (_) => const PlaceDetails(placeId: 'p1', photos: [DetailPhoto(name: 'places/p1/photos/0', authors: [])]);
      Uint8List? photo = broken ? Uint8List.fromList(const [1, 2, 3]) : null;
      api.photo = (_) => photo;
      await _openSaved(tester, rows: _rows, api: api, textScale: scale);
      // The list builds rows as they come near the screen: scroll to it first.
      await tester.scrollUntilVisible(find.text('Test Noodle House'), 100, scrollable: find.byType(Scrollable).first);
      await tester.runAsync(() => Scrollable.ensureVisible(tester.element(find.text('Test Noodle House')), alignment: 0.3));
      await _settle(tester);
      await tester.tap(find.text('Test Noodle House'));
      await _settle(tester);
      if (broken) {
        // Decoding happens outside the fake clock.
        final image = find.byWidgetPredicate((w) => w is Image && w.image is MemoryImage);
        if (image.evaluate().isNotEmpty) {
          await tester.runAsync(() => precacheImage(tester.widget<Image>(image.first).image, tester.element(image.first), onError: (_, _) {}));
          await _settle(tester);
        }
      }
      final retry = find.descendant(of: find.byType(PlacePage), matching: find.widgetWithText(TextButton, 'Try again'));
      await tester.scrollUntilVisible(retry, 200, scrollable: _page);
      await _settle(tester);
      expect(retry, findsOneWidget);
      expect(find.bySemanticsLabel('Photo didn’t load. Try again'), findsOneWidget, reason: 'screen readers hear the whole sentence');
      final tile = find.ancestor(of: retry, matching: find.byType(ClipRRect)).first;
      final label = find.descendant(of: retry, matching: find.text('Try again'));
      expect(tester.getRect(tile).contains(tester.getRect(label).bottomRight - const Offset(1, 1)), isTrue, reason: 'the label fits the tile');
      expect(api.photoRequests, hasLength(1));
      await _settle(tester);
      expect(api.photoRequests, hasLength(1), reason: 'rebuilds do not ask again');

      photo = _png;
      // As a screen reader would: the semantic tap action, not a touch.
      tester.semantics.tap(find.semantics.byLabel('Photo didn’t load. Try again'));
      await _settle(tester);
      expect(api.photoRequests, hasLength(2), reason: 'Try again asks exactly once more');
      final image = find.byWidgetPredicate((w) => w is Image && w.image is MemoryImage);
      await tester.runAsync(() => precacheImage(tester.widget<Image>(image.first).image, tester.element(image.first)));
      await _settle(tester);
      expect(retry, findsNothing);
      expect(tester.widget<Image>(image.first).image, isA<MemoryImage>().having((m) => m.bytes, 'bytes', _png), reason: 'the new photo shows');
    });
  }

  testWidgets('signing out closes the open page and clears Saved', (tester) async {
    final api = _Api()..detailsAnswer = (_) => _details;
    final (session, _, _, _) = await _openSaved(tester, rows: _rows, api: api);
    await tester.tap(find.text('Test Noodle House'));
    await _settle(tester);
    session.signOut();
    await _settle(tester);
    expect(find.text("Cravera's take"), findsNothing);
    expect(session.saved.items, isEmpty);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('Saved meets the accessibility guidelines at ${scale}x text', (tester) async {
      final handle = tester.ensureSemantics();
      final api = _Api()..detailsAnswer = (_) => _details;
      await _openSaved(tester, rows: _rows, api: api, size: scale == 1 ? const Size(412, 915) : const Size(320, 568), textScale: scale);
      await _meetsAll(tester);
      expect(tester.takeException(), isNull);

      // Mid-screen, clear of the floating nav bar.
      // The list builds rows as they come near the screen: scroll to it first.
      await tester.scrollUntilVisible(find.text('Test Noodle House'), 100, scrollable: find.byType(Scrollable).first);
      await tester.runAsync(() => Scrollable.ensureVisible(tester.element(find.text('Test Noodle House')), alignment: 0.3));
      await _settle(tester);
      await tester.tap(find.text('Test Noodle House'));
      await _settle(tester);
      expect(find.widgetWithText(TextField, 'Your note'), findsOneWidget, reason: 'the page opened');
      await _meetsAll(tester);
      await tester.drag(_page, const Offset(0, -3000));
      await _settle(tester);
      expect(find.text('Lovely broth.'), findsOneWidget, reason: 'scrolled to the reviews');
      await _meetsAll(tester);
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('a guest on Saved meets the accessibility guidelines at ${scale}x text', (tester) async {
      final handle = tester.ensureSemantics();
      await _openSaved(tester, signedIn: false, size: scale == 1 ? const Size(412, 915) : const Size(320, 568), textScale: scale);
      await _meetsAll(tester);
      handle.dispose();
    });
  }

  group('PlaceViewer', () {
    test('loads details once, retries after a failure, and drops answers after close', () async {
      final api = _Api();
      PlaceDetails? answer;
      api.detailsAnswer = (_) => answer;
      final viewer = PlaceViewer(places: api, placeId: 'p1');
      await viewer.load();
      expect(viewer.status, PlaceViewStatus.failed);
      answer = _details;
      await viewer.load();
      expect(viewer.status, PlaceViewStatus.loaded);
      expect(viewer.details?.take, 'A cozy spot for a warm bowl.');

      final late = Completer<PlaceDetails?>();
      api.detailsAnswer = (_) => late.future;
      final closed = PlaceViewer(places: api, placeId: 'p1');
      unawaited(closed.load());
      closed.dispose();
      late.complete(_details);
      await pumpEventQueue();
      expect(closed.details, isNull, reason: 'a closed page ignores late answers');
    });

    test('shows at most five photos, each loaded only when asked', () async {
      final api = _Api();
      final photos = [for (var i = 0; i < 8; i++) DetailPhoto(name: 'places/p1/photos/$i', authors: const [])];
      api.detailsAnswer = (_) => PlaceDetails(placeId: 'p1', photos: photos);
      final viewer = PlaceViewer(places: api, placeId: 'p1');
      await viewer.load();
      expect(viewer.pageGallery, hasLength(PlaceViewer.maxGallery));
      expect(api.photoRequests, isEmpty);
      viewer.loadGalleryPhoto(viewer.pageGallery.first);
      viewer.loadGalleryPhoto(viewer.pageGallery.first);
      await pumpEventQueue();
      expect(api.photoRequests, ['places/p1/photos/0'], reason: 'one request per photo');
    });
  });
}

/// Updates that answer only when released (a slow network).
class _SlowUpdates extends FakeSavedPlaces {
  final _gate = Completer<void>();
  void release() => _gate.complete();

  @override
  Future<(SavedOutcome, SavedPlace?)> update(
    SavedPlace expected, {
    SavedStatus? status,
    String? note,
    bool clearNote = false,
    int? rating,
    bool clearRating = false,
  }) async {
    await _gate.future;
    return super.update(expected, status: status, note: note, clearNote: clearNote, rating: rating, clearRating: clearRating);
  }
}
