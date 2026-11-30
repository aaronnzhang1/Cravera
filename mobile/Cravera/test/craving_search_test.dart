import 'dart:async';
import 'dart:typed_data';

import 'package:cravera/models/place_details.dart';
import 'package:cravera/models/restaurant.dart';
import 'package:cravera/services/craving_search.dart';
import 'package:cravera/services/location_service.dart';
import 'package:cravera/services/places_service.dart';
import 'package:flutter_test/flutter_test.dart';

// Fictional data only; no network.

const here = SearchLocation(latitude: 10, longitude: 20, label: 'Near you');

Restaurant place(String id) => Restaurant(placeId: id, name: 'Test Place $id', latitude: 10.001, longitude: 20.001);

/// Answers searches from a script and records every request.
class FakePlaces extends PlacesService {
  FakePlaces(this.answer, {this.photo}) : super(publishableKey: 'sb_publishable_test');

  /// Returns results for a query, or throws a [PlacesSearchException].
  FutureOr<List<Restaurant>> Function(String query) answer;

  /// The intent each answer carries; none by default.
  Map<String, Object?>? intent;

  /// Whether each answer says its places fit the craving (TASK-006).
  bool matched = true;
  final previousIntents = <Map<String, Object?>?>[];
  final localHours = <int?>[];
  final radii = <int?>[];
  final excluded = <List<String>?>[];

  /// The `than` each search sent (Cheaper / Closer, TASK-006).
  final thans = <Map<String, Object?>?>[];

  /// What each answer says nothing was ("cheaper", "closer"); none by default.
  String? nothing;

  /// Whether each answer says it compared with the card; true (a current server) by default.
  bool compared = true;

  /// Whether each answer says every match was already shown.
  bool noNewPlacesFlag = false;

  /// The server's clock to send with each answer (null: an older server).
  DateTime Function()? serverClock;
  bool closedInFlight = false;

  /// Returns photo bytes for a photo name; no photo when not set.
  FutureOr<Uint8List?> Function(String name)? photo;

  /// Avatar links asked for; none loads (the initial shows).
  final avatarRequests = <String>[];

  @override
  Future<Uint8List?> avatarBytes(String avatarUri) async {
    avatarRequests.add(avatarUri);
    return null;
  }

  final queries = <String>[];

  /// The intent each search sent back from [understand] (null: none).
  final sentIntents = <Map<String, Object?>?>[];

  /// Whether each search said its intent was read by Gemini.
  final sentUnderstood = <bool>[];

  /// The time each search was given (null: the default).
  final timesLeft = <Duration?>[];

  /// Answers the "understand" step; null (the default) is a failure, so the
  /// search runs without it, as before.
  FutureOr<UnderstandAnswer?> Function(String query)? understandAnswer;
  final understandRequests = <String>[];
  final understandRadii = <int?>[];
  final understandExcluded = <List<String>?>[];

  @override
  Future<UnderstandAnswer?> understand({
    required String query,
    required SearchLocation near,
    Map<String, Object?>? previousIntent,
    int? localHour,
    int? radiusMeters,
    List<String>? excludePlaceIds,
  }) async {
    understandRequests.add(query);
    understandRadii.add(radiusMeters);
    understandExcluded.add(excludePlaceIds);
    return understandAnswer?.call(query);
  }
  final locations = <SearchLocation>[];
  final photoRequests = <String>[];

  @override
  Future<SearchAnswer> search({
    required String query,
    required SearchLocation near,
    int? radiusMeters,
    Map<String, Object?>? previousIntent,
    int? localHour,
    List<String>? excludePlaceIds,
    Map<String, Object?>? intent,
    bool intentUnderstood = false,
    Duration? timeLeft,
    Map<String, Object?>? than,
  }) async {
    thans.add(than);
    sentIntents.add(intent);
    sentUnderstood.add(intentUnderstood);
    timesLeft.add(timeLeft);
    excluded.add(excludePlaceIds);
    queries.add(query);
    locations.add(near);
    previousIntents.add(previousIntent);
    localHours.add(localHour);
    radii.add(radiusMeters);
    return SearchAnswer(await answer(query),
        intent: this.intent, matched: matched, nothing: nothing, compared: compared, noNewPlaces: noNewPlacesFlag,
        serverTime: serverClock?.call(), closedInFlight: closedInFlight);
  }

  @override
  Future<Uint8List?> photoBytes(String photoName) async {
    photoRequests.add(photoName);
    return photo?.call(photoName);
  }

  /// Answers details requests; null (failed) when not set.
  FutureOr<PlaceDetails?> Function(String placeId)? detailsAnswer;
  final detailRequests = <String>[];
  final detailCravings = <String?>[];

  @override
  Future<PlaceDetails?> details(String placeId, {String? craving, List<int> priceLevels = const []}) async {
    detailCravings.add(craving);
    detailRequests.add(placeId);
    return detailsAnswer?.call(placeId);
  }
}

void main() {
  test('a search shows the first result, around the given location', () async {
    final places = FakePlaces((_) => [place('a'), place('b')]);
    final search = CravingSearch(places: places);

    await search.start('  ramen ', here);

    expect(search.status, SearchStatus.showing);
    expect(search.current?.placeId, 'a');
    expect(search.query, 'ramen');
    expect(places.queries, ['ramen']);
    expect(places.locations.single.latitude, 10);
  });

  test('No shows the next result without a new request, then runs out', () async {
    final places = FakePlaces((_) => [place('a'), place('b'), place('c')]);
    final search = CravingSearch(places: places);
    await search.start('ramen', here);

    search.next();
    expect(search.current?.placeId, 'b');
    search.next();
    expect(search.current?.placeId, 'c');
    expect(places.queries, hasLength(1), reason: 'No never asks the server again');

    search.next();
    expect(search.status, SearchStatus.exhausted);
    expect(search.foundNothing, isFalse);
    expect(search.current, isNull);
    expect(search.rejections, 3);
  });

  test('no results at all is "found nothing", not an error', () async {
    final search = CravingSearch(places: FakePlaces((_) => []));
    await search.start('ramen', here);
    expect(search.status, SearchStatus.exhausted);
    expect(search.foundNothing, isTrue);
  });

  test('refine runs a new search with the added text and starts from the top', () async {
    final places = FakePlaces((q) => q == 'ramen' ? [place('a')] : [place('x'), place('y')]);
    final search = CravingSearch(places: places);
    await search.start('ramen', here);
    search.next();
    expect(search.status, SearchStatus.exhausted);

    await search.refine('  spicy ');

    expect(places.queries, ['ramen', 'ramen spicy']);
    expect(search.query, 'ramen spicy');
    expect(search.current?.placeId, 'x');
    expect(search.rejections, 0);
  });

  test('each failure is reported, and retry repeats the same search', () async {
    for (final error in PlacesSearchError.values) {
      var fail = true;
      final places = FakePlaces((_) => fail ? throw PlacesSearchException(error) : [place('a')]);
      final search = CravingSearch(places: places);

      await search.start('ramen', here);
      expect(search.status, SearchStatus.failed, reason: '$error');
      expect(search.error, error);

      fail = false;
      await search.retry();
      expect(search.status, SearchStatus.showing, reason: '$error');
      expect(places.queries, ['ramen', 'ramen']);
    }
  });

  test('without a publishable key every search fails as not configured', () async {
    final search = CravingSearch();
    await search.start('ramen', here);
    expect(search.status, SearchStatus.failed);
    expect(search.error, PlacesSearchError.notConfigured);
  });

  test('the newest search wins: a slow older answer is dropped', () async {
    final slow = Completer<List<Restaurant>>();
    final places = FakePlaces((q) => q == 'slow' ? slow.future : [place('new')]);
    final search = CravingSearch(places: places);

    final first = search.start('slow', here);
    await search.start('fast', here);
    slow.complete([place('old')]);
    await first;

    expect(search.query, 'fast');
    expect(search.current?.placeId, 'new');
  });

  test('reset drops a search still in flight', () async {
    final slow = Completer<List<Restaurant>>();
    final search = CravingSearch(places: FakePlaces((_) => slow.future));

    final pending = search.start('ramen', here);
    search.reset();
    slow.complete([place('late')]);
    await pending;

    expect(search.status, SearchStatus.idle);
    expect(search.current, isNull);
  });

  test('a refine never shows a place already said No to, and sends their IDs (TASK-005)', () async {
    // The server keeps answering with the same places, rejected ones first.
    final places = FakePlaces((_) => [place('a'), place('b'), place('c'), place('d')]);
    places.intent = {'textQuery': 'tacos'};
    final search = CravingSearch(places: places);
    await search.start('tacos', here);
    expect(search.current?.placeId, 'a');
    search.next();
    expect(search.current?.placeId, 'b');

    await search.refine('cheaper');
    expect(places.excluded.last, ['a', 'b'], reason: 'the server is told what was shown');
    expect(search.current?.placeId, 'c', reason: 'never a place already seen');
    search.next();
    expect(search.current?.placeId, 'd');

    await search.refine('no seafood');
    expect(places.excluded.last, ['a', 'b', 'c', 'd']);
    expect(search.status, SearchStatus.exhausted, reason: 'everything was already seen');
    expect(search.noNewPlaces, isTrue, reason: '"no new places", not "nothing open"');

    // A new craving is a new session.
    await search.start('ramen', here);
    expect(places.excluded.last, isNull);
    expect(search.current?.placeId, 'a');
  });

  test('closest places only while the server says nothing fit (TASK-006)', () async {
    final places = FakePlaces((_) => [place('a'), place('b')]);
    places.matched = false;
    final search = CravingSearch(places: places);
    await search.start('omakase', here);
    expect(search.status, SearchStatus.closest, reason: 'listed in the chat, not presented as the pick');
    search.openClosest('a');
    expect(search.closestOnly, isTrue);
    search.next();
    expect(search.closestOnly, isTrue, reason: 'every place of that answer is only close');

    places.matched = true;
    await search.start('ramen', here);
    expect(search.closestOnly, isFalse);
    search.reset();
    expect(search.closestOnly, isFalse);
  });

  test('nothing fit: the closest places are listed, and nothing loads until one is opened (TASK-UI-5)', () async {
    Restaurant withPhoto(String id) => Restaurant(
        placeId: id, name: 'Test Place $id', latitude: 10.001, longitude: 20.001, photoName: 'places/$id/photos/p');
    final places = FakePlaces((_) => [for (final id in ['a', 'b', 'c', 'd']) withPhoto(id)], photo: (_) => null)
      ..matched = false;
    final search = CravingSearch(places: places);
    await search.start('omakase', here);
    expect(search.status, SearchStatus.closest);
    expect(search.current, isNull);
    expect([for (final p in search.closestPlaces) p.placeId], ['a', 'b', 'c'], reason: "at most three, in the server's order");
    expect(places.detailRequests, isEmpty, reason: 'no details for a place nobody opened');
    expect(places.photoRequests, isEmpty, reason: 'no photo for a place nobody opened');

    search.openClosest('c');
    expect(search.status, SearchStatus.showing);
    expect(search.current?.placeId, 'c');
    expect(places.queries, ['omakase'], reason: 'opening a listed place never searches again');
    expect(places.detailRequests, ['c']);
    expect(places.photoRequests, ['places/c/photos/p'], reason: "the search's one photo, for the place opened");

    search.next();
    expect(search.current?.placeId, 'a', reason: "No walks on through the rest, in the server's order");
    search.next();
    search.next();
    expect(search.current?.placeId, 'd');
    expect(places.photoRequests, hasLength(1), reason: 'No still never fetches a photo');
    expect(search.closestPlaces, isEmpty, reason: 'the list is only for the chat');
  });

  test('refining from the list changes the same search and leaves out the places it showed (TASK-UI-5)', () async {
    final places = FakePlaces((_) => [place('a'), place('b'), place('c'), place('d')])
      ..matched = false
      ..intent = {'textQuery': 'omakase'};
    final search = CravingSearch(places: places);
    await search.start('omakase', here);
    expect([for (final p in search.closestPlaces) p.placeId], ['a', 'b', 'c']);
    for (final p in search.closestPlaces) {
      search.closestRowShown(p.placeId); // the chat, as each row becomes visible
    }
    search.closestRowShown('not-in-this-answer');
    await search.refine('something similar');
    expect(places.queries, ['omakase', 'something similar']);
    expect(places.previousIntents.last, {'textQuery': 'omakase'}, reason: 'a refine of this search, not a restart');
    expect(places.excluded.last, ['a', 'b', 'c'], reason: 'the guest saw these; the same list must not come straight back');
    expect(search.messages, ['omakase', 'something similar']);
    expect([for (final p in search.closestPlaces) p.placeId], ['d'], reason: 'a place never listed is still eligible');
  });

  test('only rows that were on screen are left out of a refine, and they stay left out after a place is opened (TASK-UI-5)', () async {
    final server = DateTime.utc(2026, 1, 1, 20);
    var watch = Duration.zero;
    Restaurant at(String id, int? minutes) => Restaurant(
        placeId: id, name: 'Test Place $id', latitude: 10.001, longitude: 20.001,
        closesAt: minutes == null ? null : server.add(Duration(minutes: minutes)));
    final places = FakePlaces((q) => q == 'omakase' ? [at('a', 5), at('b', null), at('c', null), at('d', null)] : <Restaurant>[])
      ..matched = false
      ..serverClock = (() => server);
    final search = CravingSearch(places: places, clock: () => server, elapsed: () => watch);
    await search.start('omakase', here);
    for (final id in ['a', 'b', 'c']) {
      search.closestRowShown(id);
    }
    watch = const Duration(minutes: 5); // "a" closes; "d" takes its row
    expect([for (final p in search.closestPlaces) p.placeId], ['b', 'c', 'd']);

    // A suggestion tapped before "d" has appeared: "d" was never seen.
    await search.refine('something similar');
    expect(places.excluded.last, ['a', 'b', 'c'], reason: 'a row that never appeared stays eligible');

    // Again, but "d" appears, and then another row is opened: "d" stays seen.
    watch = Duration.zero;
    await search.start('omakase', here);
    for (final id in ['a', 'b', 'c']) {
      search.closestRowShown(id);
    }
    watch = const Duration(minutes: 5);
    search.closestRowShown('d');
    search.openClosest('b');
    expect(search.current?.placeId, 'b');
    await search.refine('something similar');
    expect(places.excluded.last, unorderedEquals(['a', 'b', 'c', 'd']), reason: 'opening a place forgets none of the rows shown');
  });

  test('a second refine while one is on its way sends nothing (TASK-UI-5)', () async {
    final gate = Completer<List<Restaurant>>();
    final places = FakePlaces((q) => q == 'omakase' ? <Restaurant>[] : gate.future);
    final search = CravingSearch(places: places);
    await search.start('omakase', here);
    final one = search.refine('surprise me');
    await search.refine('surprise me');
    await search.retry();
    expect(search.messages, ['omakase', 'surprise me'], reason: 'one bubble');
    gate.complete([place('a')]);
    await one;
    expect(places.understandRequests, hasLength(2), reason: 'the craving and one refine');
    expect(places.queries, hasLength(2), reason: 'the craving and one refine');
    expect(search.current?.placeId, 'a');
  });

  test('a listed place that closes leaves the list; once all have closed the results are out of date (TASK-UI-5)', () async {
    final server = DateTime.utc(2026, 1, 1, 20);
    var watch = Duration.zero;
    Restaurant closing(String id, int minutes) => Restaurant(
        placeId: id, name: 'Test Place $id', latitude: 10.001, longitude: 20.001, closesAt: server.add(Duration(minutes: minutes)));
    final places = FakePlaces((_) => [closing('a', 5), closing('b', 10)])
      ..matched = false
      ..serverClock = (() => server);
    final search = CravingSearch(places: places, clock: () => server, elapsed: () => watch);
    await search.start('omakase', here);
    expect([for (final p in search.closestPlaces) p.placeId], ['a', 'b']);
    expect(search.untilNextChange, const Duration(minutes: 5), reason: 'the screen wakes when the first listed place closes');

    watch = const Duration(minutes: 5);
    expect([for (final p in search.closestPlaces) p.placeId], ['b'], reason: 'closed at that very moment');
    search.openClosest('a');
    expect(search.status, SearchStatus.closest, reason: "a place that has closed can't be opened");
    expect(places.detailRequests, isEmpty);

    watch = const Duration(minutes: 10);
    expect(search.isFresh, isFalse, reason: 'nothing listed is open any more');
    expect(search.checkFresh(), isFalse);
    expect(search.status, SearchStatus.expired);
    expect(search.closestPlaces, isEmpty);
  });

  test('after more than 100 places, the earliest still never comes back', () async {
    var batch = 0;
    // Each answer: 30 new places, plus the very first place again.
    final places = FakePlaces((_) {
      final start = batch++ * 30;
      return [place('p0'), for (var i = start; i < start + 30; i++) place('p${i + 1}')];
    });
    places.intent = {'textQuery': 'tacos'};
    final search = CravingSearch(places: places);
    await search.start('tacos', here);
    for (var round = 0; round < 5; round++) {
      while (search.status == SearchStatus.showing) {
        search.next();
      }
      await search.refine('more');
    }
    expect(places.excluded.last!.length, CravingSearch.maxExcluded, reason: 'the request stays capped');
    expect(places.excluded.last, isNot(contains('p0')), reason: 'the oldest fell off the request');
    expect(search.current?.placeId, isNot('p0'), reason: 'but the app still filters it');
  });

  test('refreshing an expired refine never brings back a place said No to', () async {
    var now = DateTime(2026, 1, 1, 12);
    final places = FakePlaces((_) => [place('a'), place('b'), place('c')]);
    places.intent = {'textQuery': 'tacos'};
    final search = CravingSearch(places: places, clock: () => now);
    await search.start('tacos', here);
    await search.refine('cheaper'); // shows b (a was shown first)
    expect(search.current?.placeId, 'b');
    search.next(); // No to b
    expect(search.current?.placeId, 'c');
    now = now.add(const Duration(minutes: 16));
    expect(search.checkFresh(), isFalse);
    await search.retry(); // "Search again"
    expect(search.current?.placeId, 'c', reason: 'b was said No to; c is still fine to show');
    expect(places.excluded.last, containsAll(['a', 'b']));
  });

  test('a retry sends the same exclusions as the request it repeats', () async {
    var fail = false;
    final places = FakePlaces((_) => fail ? throw const PlacesSearchException(PlacesSearchError.network) : [place('a'), place('b'), place('c')]);
    places.intent = {'textQuery': 'tacos'};
    final search = CravingSearch(places: places);
    await search.start('tacos', here);
    fail = true;
    await search.refine('cheaper');
    expect(search.status, SearchStatus.failed);
    fail = false;
    await search.retry();
    expect(places.excluded.sublist(1), [['a'], ['a']]);
    expect(search.current?.placeId, 'b');
  });

  test('results older than 15 minutes expire before No or Yes can use them', () async {
    var now = DateTime(2026, 1, 1, 12);
    final places = FakePlaces((_) => [place('a'), place('b')]);
    final search = CravingSearch(places: places, clock: () => now);
    await search.start('ramen', here);

    now = now.add(const Duration(minutes: 14, seconds: 59));
    expect(search.checkFresh(), isTrue, reason: 'a second short of 15 minutes is still fresh');
    expect(search.untilNextChange, const Duration(seconds: 1), reason: 'the screen wakes at the 15 minutes');

    // At the 15 minutes themselves they are gone: a timer set for that moment finds them expired.
    now = now.add(const Duration(seconds: 1));
    expect(search.isFresh, isFalse);
    search.next();
    expect(search.status, SearchStatus.expired, reason: 'No checks the age first');
    expect(search.current, isNull);

    await search.retry();
    expect(search.status, SearchStatus.showing);
    expect(search.current?.placeId, 'a');
    expect(places.queries, ['ramen', 'ramen']);
  });

  test("a pick expires at Google's closing time, before the 15 minutes are up", () async {
    var now = DateTime.utc(2026, 1, 1, 20);
    final closes = now.add(const Duration(minutes: 10));
    final places = FakePlaces((_) => [
          Restaurant(placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001, closesAt: closes),
          place('b'),
        ])
      ..serverClock = () => DateTime.utc(2026, 1, 1, 20);
    final search = CravingSearch(places: places, clock: () => now, elapsed: () => Duration.zero);
    await search.start('ramen', here);
    expect(search.nextChange, closes, reason: 'already within "closes soon": the next change is closing');
    expect(search.untilNextChange, const Duration(minutes: 10));

    now = closes.subtract(const Duration(seconds: 1));
    expect(search.isFresh, isTrue);
    now = closes;
    expect(search.isFresh, isFalse, reason: 'closed now, though only 10 minutes old');
    expect(search.checkFresh(), isFalse);
    expect(search.status, SearchStatus.expired);
    expect(search.current, isNull, reason: "Let's go can't send anyone there");
  });

  test("a phone clock 5 minutes slow can't keep a closed place open: the server's clock decides", () async {
    final server = DateTime.utc(2026, 1, 1, 20);
    var phone = server.subtract(const Duration(minutes: 5));
    var watch = Duration.zero;
    final closes = server.add(const Duration(minutes: 2));
    final places = FakePlaces((_) => [Restaurant(placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001, closesAt: closes)])
      ..serverClock = () => server;
    final search = CravingSearch(places: places, clock: () => phone, elapsed: () => watch);
    await search.start('ramen', here);
    expect(search.now, server, reason: 'the server clock, not the phone');
    watch += const Duration(minutes: 3);
    phone = phone.add(const Duration(minutes: 3)); // the phone reads 3 min before closing; it closed a minute ago
    expect(phone.isBefore(closes), isTrue);
    expect(search.isFresh, isFalse);
    expect(search.checkFresh(), isFalse, reason: "Let's go / directions are refused");
    expect(search.status, SearchStatus.expired);
  });

  test('setting the phone clock back after a search changes nothing: only the stopwatch moves time', () async {
    final server = DateTime.utc(2026, 1, 1, 20);
    var phone = server;
    var watch = Duration.zero;
    final closes = server.add(const Duration(minutes: 10));
    final places = FakePlaces((_) => [Restaurant(placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001, closesAt: closes)])
      ..serverClock = () => server;
    final search = CravingSearch(places: places, clock: () => phone, elapsed: () => watch);
    await search.start('ramen', here);
    phone = phone.subtract(const Duration(hours: 1)); // set back an hour
    watch += const Duration(minutes: 10);
    expect(search.now, closes);
    expect(search.checkFresh(), isFalse, reason: 'closed by the stopwatch, though the phone says 9:10');
  });

  test("deep sleep (the stopwatch stopped, the phone clock didn't) still expires the pick at closing", () async {
    final server = DateTime.utc(2026, 1, 1, 20);
    var phone = server;
    var watch = Duration.zero;
    final closes = server.add(const Duration(minutes: 10));
    final places = FakePlaces((_) => [Restaurant(placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001, closesAt: closes)])
      ..serverClock = () => server;
    final search = CravingSearch(places: places, clock: () => phone, elapsed: () => watch);
    await search.start('ramen', here);
    phone = phone.add(const Duration(minutes: 11)); // asleep: only the phone clock moved
    expect(search.checkFresh(), isFalse);
  });

  test('a phone two days behind: the server time still decides', () async {
    final server = DateTime.utc(2026, 1, 3, 20);
    final phone = DateTime.utc(2026, 1, 1, 20);
    var watch = Duration.zero;
    final closes = server.add(const Duration(minutes: 5));
    final places = FakePlaces((_) => [Restaurant(placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001, closesAt: closes)])
      ..serverClock = () => server;
    final search = CravingSearch(places: places, clock: () => phone, elapsed: () => watch);
    await search.start('ramen', here);
    expect(search.now, server);
    watch += const Duration(minutes: 6);
    expect(search.checkFresh(), isFalse, reason: 'closed, though the phone thinks it is two days earlier');
  });

  test('hours without a server clock (an older server) are dropped: no closing claims on a slow phone', () async {
    final closes = DateTime.utc(2026, 1, 1, 22);
    final places = FakePlaces((_) => [
          Restaurant(
            placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001,
            closesAt: closes, closesLocal: '2026-01-01T22:00', hoursDate: '2026-01-01', hoursToday: '9:00 AM – 10:00 PM',
            dayEndsAt: DateTime.utc(2026, 1, 2),
          ),
        ]);
    final search = CravingSearch(places: places, clock: () => DateTime.utc(2026, 1, 1, 21, 50));
    await search.start('ramen', here);
    final shown = search.current!;
    expect([shown.closesAt, shown.closesLocal, shown.hoursDate, shown.hoursToday, shown.dayEndsAt], everyElement(isNull));
    expect(shown.name, 'Test Place a');
  });

  test('without a server time (an older server) the phone clock is used', () async {
    final phone = DateTime.utc(2026, 1, 1, 20);
    final places = FakePlaces((_) => [place('a')]);
    final search = CravingSearch(places: places, clock: () => phone);
    await search.start('ramen', here);
    expect(search.now, phone);
  });

  test("Not this skips a place that has closed since the search: no details for it, no new search", () async {
    final server = DateTime.utc(2026, 1, 1, 20);
    var phone = server;
    Restaurant at(String id, Duration open) =>
        Restaurant(placeId: id, name: 'Test Place $id', latitude: 10.001, longitude: 20.001, closesAt: server.add(open));
    final places = FakePlaces((_) => [at('a', const Duration(hours: 2)), at('b', const Duration(minutes: 5)), at('c', const Duration(hours: 2))])
      ..serverClock = (() => server)
      ..detailsAnswer = (_) => null;
    final search = CravingSearch(places: places, clock: () => phone, elapsed: () => Duration.zero);
    await search.start('ramen', here);
    expect(search.current?.placeId, 'a');
    phone = phone.add(const Duration(minutes: 6)); // b closed meanwhile
    search.next();
    expect(search.current?.placeId, 'c');
    expect(places.detailRequests, isNot(contains('b')));
    expect(places.queries, ['ramen'], reason: 'no new search');
  });

  test('a phone clock jumped forward wakes the card at "closes soon" by the stopwatch, not early', () async {
    final server = DateTime.utc(2026, 1, 1, 20);
    var phone = server;
    final closes = server.add(const Duration(minutes: 50));
    final places = FakePlaces((_) => [Restaurant(placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001, closesAt: closes)])
      ..serverClock = (() => server);
    final search = CravingSearch(places: places, clock: () => phone, elapsed: () => Duration.zero);
    await search.start('ramen', here);
    phone = phone.add(const Duration(minutes: 10));
    expect(search.now, server.add(const Duration(minutes: 10)), reason: 'expiry stays cautious');
    expect(search.earliestNow, server);
    expect(search.untilNextChange, const Duration(minutes: 5), reason: '"closes soon" at 45 min to go by the stopwatch');
  });

  test('the earliest clock starts when the answer arrives: a slow search cannot make "Closes soon" early', () async {
    final server = DateTime.utc(2026, 1, 1, 20);
    var watch = Duration.zero;
    final closes = server.add(const Duration(minutes: 45, seconds: 3));
    final places = FakePlaces((_) {
      watch += const Duration(seconds: 6); // the search takes 6 s; the server stamps at its end
      return [Restaurant(placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001, closesAt: closes)];
    })
      ..serverClock = (() => server);
    final search = CravingSearch(places: places, clock: () => server, elapsed: () => watch);
    await search.start('ramen', here);
    expect(search.earliestNow, server, reason: 'not server + 6 s');
    expect(search.now, server.add(const Duration(seconds: 6)), reason: 'expiry stays cautious');
    expect(search.untilNextChange, const Duration(seconds: 3), reason: '"closes soon" 3 s away by the earliest clock');
  });

  test('when every match closed on the way, the answer is "out of date", not "nothing open matched"', () async {
    final server = DateTime.utc(2026, 1, 1, 21, 59, 55);
    var watch = Duration.zero;
    final places = FakePlaces((_) {
      watch += const Duration(seconds: 6);
      return [Restaurant(placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001, closesAt: DateTime.utc(2026, 1, 1, 22))];
    })
      ..serverClock = (() => server);
    final search = CravingSearch(places: places, clock: () => server, elapsed: () => watch);
    await search.start('ramen', here);
    expect(search.status, SearchStatus.expired);
    expect(search.current, isNull);
    expect(search.foundNothing, isFalse);
  });

  test('the server saying its matches closed in flight reads "out of date", not "nothing open matched"', () async {
    final places = FakePlaces((_) => [])..closedInFlight = true;
    final search = CravingSearch(places: places);
    await search.start('ramen', here);
    expect(search.status, SearchStatus.expired);
    expect(search.foundNothing, isFalse);
    expect(places.detailRequests, isEmpty);
  });

  test('a place closed on the way to the app is never shown', () async {
    final server = DateTime.utc(2026, 1, 1, 20);
    final places = FakePlaces((_) => [
          Restaurant(placeId: 'gone', name: 'Test Place gone', latitude: 10.001, longitude: 20.001, closesAt: server),
          place('b'),
        ])
      ..serverClock = () => server;
    final search = CravingSearch(places: places, clock: () => server, elapsed: () => Duration.zero);
    await search.start('ramen', here);
    expect(search.current?.placeId, 'b');
  });

  test('the next change is "closes soon", then closing, then the 15 minutes', () async {
    final now = DateTime.utc(2026, 1, 1, 20);
    final closes = now.add(const Duration(hours: 1));
    final places = FakePlaces((_) => [Restaurant(placeId: 'a', name: 'Test Place a', latitude: 10.001, longitude: 20.001, closesAt: closes)])
      ..serverClock = () => now;
    final search = CravingSearch(places: places, clock: () => now, elapsed: () => Duration.zero);
    await search.start('ramen', here);
    expect(search.nextChange, now.add(CravingSearch.freshFor), reason: 'the 15 minutes come before "closes soon" at 15 min to go');

    final late = FakePlaces((_) => [Restaurant(placeId: 'b', name: 'Test Place b', latitude: 10.001, longitude: 20.001, closesAt: now.add(const Duration(minutes: 50)))])
      ..serverClock = () => now;
    final search2 = CravingSearch(places: late, clock: () => now, elapsed: () => Duration.zero);
    await search2.start('ramen', here);
    expect(search2.nextChange, now.add(const Duration(minutes: 5)), reason: '"closes soon" starts 45 minutes before closing');
  });

  test('a craving longer than the server accepts fails without a request', () async {
    final places = FakePlaces((_) => [place('a')]);
    final search = CravingSearch(places: places);

    await search.start('x' * (CravingSearch.maxQueryLength + 1), here);
    expect(search.status, SearchStatus.failed);
    expect(search.error, PlacesSearchError.rejected);
    expect(search.queryTooLong, isTrue);
    expect(places.queries, isEmpty);

    await search.start('x' * CravingSearch.maxQueryLength, here);
    expect(search.status, SearchStatus.showing, reason: 'exactly the limit is fine');
  });

  test('a refine that makes the craving too long is stopped, not sent', () async {
    final places = FakePlaces((_) => [place('a')]);
    final search = CravingSearch(places: places);
    await search.start('x' * (CravingSearch.maxQueryLength - 3), here);

    await search.refine('spicy');
    expect(search.queryTooLong, isTrue);
    expect(places.queries, hasLength(1));
  });

  test('only the first pick gets a photo; No makes no Google request', () async {
    Restaurant withPhoto(String id) =>
        Restaurant(placeId: id, name: 'Test Place $id', photoName: 'places/$id/photos/p', latitude: 10, longitude: 20);
    final places = FakePlaces(
      (_) => [withPhoto('a'), withPhoto('b'), withPhoto('c')],
      photo: (name) => Uint8List.fromList(name.split('/')[1].codeUnits),
    );
    final search = CravingSearch(places: places);

    await search.start('ramen', here);
    await Future<void>.delayed(Duration.zero);
    expect(places.photoRequests, ['places/a/photos/p'], reason: 'not all 20 results');
    expect(search.currentPhoto, 'a'.codeUnits);

    search.next();
    search.next();
    await Future<void>.delayed(Duration.zero);
    expect(places.photoRequests, ['places/a/photos/p'], reason: 'photos stay free: first pick only');
    expect(search.currentPhoto, isNull, reason: 'later picks show the placeholder');
  });

  test('no photo, or a failed photo, leaves the card without one', () async {
    final places = FakePlaces(
      (_) => [place('no-name'), Restaurant(placeId: 'x', name: 'X', photoName: 'places/x/photos/p', latitude: 1, longitude: 2)],
    );
    final search = CravingSearch(places: places);
    await search.start('ramen', here);
    await Future<void>.delayed(Duration.zero);
    expect(places.photoRequests, isEmpty, reason: 'a place without a photo name asks for nothing');
    expect(search.currentPhoto, isNull);

    search.next();
    await Future<void>.delayed(Duration.zero);
    expect(places.photoRequests, isEmpty);
    expect(search.currentPhoto, isNull);
  });

  test('a photo that arrives after a new search is dropped', () async {
    final late = Completer<Uint8List?>();
    final places = FakePlaces(
      (q) => [Restaurant(placeId: q, name: q, photoName: 'places/$q/photos/p', latitude: 1, longitude: 2)],
      photo: (name) => name.contains('old') ? late.future : null,
    );
    final search = CravingSearch(places: places);
    await search.start('old', here);
    await search.start('new', here);
    late.complete(Uint8List.fromList([1, 2, 3]));
    await Future<void>.delayed(Duration.zero);
    expect(search.current?.placeId, 'new');
    expect(search.currentPhoto, isNull);
  });

  test('empty cravings are ignored', () async {
    final places = FakePlaces((_) => [place('a')]);
    final search = CravingSearch(places: places);
    await search.start('   ', here);
    expect(search.status, SearchStatus.idle);
    expect(places.queries, isEmpty);
  });

  test('refine sends only the added text with the current intent, so the server changes the search', () async {
    final places = FakePlaces((_) => [place('a')])..intent = {'textQuery': 'tacos', 'priceLevels': <int>[]};
    final search = CravingSearch(places: places, clock: () => DateTime(2026, 11, 26, 21, 30));
    await search.start('cheap late-night tacos', here);
    await search.refine(' cheaper ');

    expect(places.queries, ['cheap late-night tacos', 'cheaper']);
    expect(places.previousIntents, [null, {'textQuery': 'tacos', 'priceLevels': <int>[]}]);
    expect(places.localHours, [21, 21]);
    expect(search.query, 'cheap late-night tacos cheaper', reason: 'the screen still shows the whole craving');
  });

  test('retry after a failed refine resends the same refine', () async {
    var fail = false;
    final places = FakePlaces((_) => fail ? throw const PlacesSearchException(PlacesSearchError.network) : [place('a')])
      ..intent = {'textQuery': 'tacos'};
    final search = CravingSearch(places: places);
    await search.start('tacos', here);
    fail = true;
    await search.refine('no seafood');
    expect(search.status, SearchStatus.failed);
    fail = false;
    await search.retry();

    expect(places.queries, ['tacos', 'no seafood', 'no seafood']);
    expect(places.previousIntents.last, {'textQuery': 'tacos'});
  });

  group('two-step search (TASK-UI-4)', () {
    const ramenIntent = <String, Object?>{
      'textQuery': 'cozy ramen near me please!!',
      'includedType': 'ramen_restaurant',
      'priceLevels': [1, 2],
      'distance': 'near',
      'wants': ['cozy'],
      'avoids': ['seafood'],
    };

    test('labels come from the intent fields only, never the search text', () {
      expect(understoodLabels(ramenIntent), ['ramen', 'cozy', 'no seafood', r'$–$$', 'nearby']);
      expect(understoodLabels(const {'textQuery': 'tacos', 'priceLevels': [3]}), [r'$$$']);
      expect(understoodLabels(const {'textQuery': 'tacos'}), isEmpty);
      expect(understoodLabels(ramenIntent).join(' '), isNot(contains('please')), reason: 'textQuery is never shown');
    });

    test('Cravera understands first, shows it while searching, then searches with that intent', () async {
      final gate = Completer<List<Restaurant>>();
      final places = FakePlaces((_) => gate.future)..understandAnswer = (_) => UnderstandAnswer(intent: ramenIntent, understood: true);
      final search = CravingSearch(places: places);
      final done = search.start('cozy ramen', here);
      await pumpEventQueue();
      expect(search.status, SearchStatus.loading);
      expect(search.understanding, isFalse);
      expect(search.understood, ['ramen', 'cozy', 'no seafood', r'$–$$', 'nearby']);
      expect(places.sentIntents.single, ramenIntent, reason: 'the server is not asked to understand twice');
      expect(places.sentUnderstood.single, isTrue);
      gate.complete([place('a')]);
      await done;
      expect(search.status, SearchStatus.showing);
      expect(search.understood, isNull, reason: 'only shown while searching');
    });

    test('while understanding, the first step is pending; a fallback shows no labels', () async {
      final read = Completer<UnderstandAnswer?>();
      final places = FakePlaces((_) => [place('a')])..understandAnswer = (_) => read.future;
      final search = CravingSearch(places: places);
      final done = search.start('tacos', here);
      await pumpEventQueue();
      expect(search.understanding, isTrue);
      expect(search.understood, isNull);
      read.complete(const UnderstandAnswer(intent: {'textQuery': 'tacos'}, understood: false));
      await done;
      expect(places.sentIntents.single, {'textQuery': 'tacos'});
      expect(places.sentUnderstood.single, isFalse, reason: 'a fallback: the server skips Gemini');
    });

    test('if understanding fails, the search runs as before, without an intent', () async {
      final places = FakePlaces((_) => [place('a')]); // understand answers null
      final search = CravingSearch(places: places);
      await search.start('tacos', here);
      expect(search.status, SearchStatus.showing);
      expect(places.understandRequests, ['tacos']);
      expect(places.sentIntents.single, isNull);
    });

    test('labels show only known wishes and cuisines: no venue names or invented phrases', () {
      expect(
        understoodLabels(const {
          'includedType': 'night_club',
          'wants': ['like daves hot chicken', 'cozy', 'Late-Night', 'the best in town'],
          'avoids': ['daves', 'seafood'],
        }),
        ['cozy', 'late night', 'no seafood'],
      );
    });

    test('an older server that searched in the understand call: its answer is used, no second search', () async {
      final places = FakePlaces((_) => throw StateError('must not search again'))
        ..understandAnswer = (_) => UnderstandAnswer(legacy: SearchAnswer([place('a')], intent: ramenIntent));
      final search = CravingSearch(places: places);
      await search.start('cozy ramen', here);
      expect(search.status, SearchStatus.showing);
      expect(search.current?.placeId, 'a');
      expect(places.queries, isEmpty);
    });

    test("the understand call carries the search's radius and exclusions (an older server searches on it)", () async {
      final places = FakePlaces((_) => [place('a'), place('b')])..intent = ramenIntent;
      final search = CravingSearch(places: places)..radiusMeters = 1000;
      await search.start('cozy ramen', here);
      search.next();
      await search.refine('cheaper');
      expect(places.understandRadii, [1000, 1000]);
      expect(places.understandExcluded.last, ['a', 'b']);
    });

    test('the search gets only what is left of one wait, never a fresh full timeout', () async {
      final places = FakePlaces((_) => [place('a')])
        ..understandAnswer = (_) async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          return UnderstandAnswer(intent: ramenIntent, understood: true);
        };
      final search = CravingSearch(places: places);
      await search.start('cozy ramen', here);
      final left = places.timesLeft.single!;
      expect(left, lessThanOrEqualTo(places.timeout - const Duration(milliseconds: 300)));
      expect(left, greaterThan(const Duration(seconds: 1)));
    });

    test('a refine understands the new words with the previous intent', () async {
      final places = FakePlaces((_) => [place('a'), place('b')])..intent = ramenIntent;
      final search = CravingSearch(places: places);
      await search.start('cozy ramen', here);
      await search.refine('cheaper');
      expect(places.understandRequests, ['cozy ramen', 'cheaper']);
    });
  });

  group('details (TASK-UI-4)', () {
    test('each place shown loads its details by itself, once; places not reached load nothing', () async {
      final places = FakePlaces((_) => [place('a'), place('b'), place('c')])
        ..detailsAnswer = (id) => PlaceDetails(placeId: id, editorialSummary: 'Fictional summary');
      final search = CravingSearch(places: places);
      await search.start('tacos', here);
      expect(search.currentDetails!.status, DetailsStatus.loading);
      search.openDetails(); // a rebuild or tap while loading sends nothing
      await pumpEventQueue();
      expect(places.detailRequests, ['a']);
      expect(search.currentDetails!.status, DetailsStatus.loaded);
      expect(search.currentDetails!.details!.editorialSummary, 'Fictional summary');
      search.openDetails(); // already loaded: nothing new
      search.next();
      await pumpEventQueue();
      expect(places.detailRequests, ['a', 'b']); // 'c' not reached
    });

    test('a failed load can be tried again', () async {
      final places = FakePlaces((_) => [place('a')]);
      final search = CravingSearch(places: places);
      await search.start('tacos', here);
      search.openDetails();
      await pumpEventQueue();
      expect(search.currentDetails!.status, DetailsStatus.failed);

      places.detailsAnswer = (id) => PlaceDetails(placeId: id);
      search.openDetails();
      await pumpEventQueue();
      expect(places.detailRequests, ['a', 'a']);
      expect(search.currentDetails!.status, DetailsStatus.loaded);
    });

    test('details that arrive after a new search or reset are dropped', () async {
      final gates = <Completer<PlaceDetails?>>[];
      final places = FakePlaces((_) => [place('a')])
        ..detailsAnswer = (_) {
          gates.add(Completer<PlaceDetails?>());
          return gates.last.future;
        };
      final search = CravingSearch(places: places);
      await search.start('tacos', here); // loads by itself
      search.reset();
      await search.start('tacos', here); // the new search's own request
      gates.first.complete(const PlaceDetails(placeId: 'a', editorialSummary: 'Old'));
      await pumpEventQueue();
      expect(gates.length, 2);
      expect(search.currentDetails!.status, DetailsStatus.loading); // the old answer is ignored
    });
  });

  group('gallery (TASK-UI-4)', () {
    DetailPhoto photo(String n) => DetailPhoto(name: n, authors: const [PhotoAuthor(name: 'Test Author')]);

    test('a gallery photo is fetched only when asked, once; the search photo is reused', () async {
      final first = Restaurant(placeId: 'a', name: 'Test Place a', photoName: 'places/a/photos/p0');
      final places = FakePlaces((_) => [first])..photo = (n) => Uint8List.fromList([n.length]);
      final search = CravingSearch(places: places);
      await search.start('tacos', here);
      await pumpEventQueue();
      expect(places.photoRequests, ['places/a/photos/p0']);

      search.loadGalleryPhoto(photo('places/a/photos/p0')); // already have it
      expect(places.photoRequests, ['places/a/photos/p0']);
      expect(search.galleryPhoto('places/a/photos/p0'), isNotNull);

      expect(search.galleryPhoto('places/a/photos/p1'), isNull);
      search.loadGalleryPhoto(photo('places/a/photos/p1'));
      search.loadGalleryPhoto(photo('places/a/photos/p1'));
      await pumpEventQueue();
      expect(places.photoRequests, ['places/a/photos/p0', 'places/a/photos/p1']);
      expect(search.galleryPhoto('places/a/photos/p1'), isNotNull);
    });

    test('a gallery photo that arrives after a reset is dropped', () async {
      final gate = Completer<Uint8List?>();
      final places = FakePlaces((_) => [place('a')])..photo = (_) => gate.future;
      final search = CravingSearch(places: places);
      await search.start('tacos', here);
      search.loadGalleryPhoto(photo('places/a/photos/p1'));
      search.reset();
      await search.start('tacos', here);
      gate.complete(Uint8List.fromList([1]));
      await pumpEventQueue();
      expect(search.galleryPhoto('places/a/photos/p1'), isNull);
    });
  });

  group('gallery failures (TASK-UI-4 review)', () {
    DetailPhoto photo(String n) => DetailPhoto(name: n, authors: const [PhotoAuthor(name: 'Test Author')]);

    test('a failed photo is not asked again on rebuilds, only on Try again', () async {
      Uint8List? answer;
      final places = FakePlaces((_) => [place('a')])..photo = (_) => answer;
      final search = CravingSearch(places: places);
      await search.start('tacos', here);
      search.loadGalleryPhoto(photo('places/a/photos/p1'));
      await pumpEventQueue();
      expect(search.galleryFailed('places/a/photos/p1'), isTrue);
      search.loadGalleryPhoto(photo('places/a/photos/p1')); // a rebuild
      expect(places.photoRequests, ['places/a/photos/p1']);

      answer = Uint8List.fromList([1]);
      search.loadGalleryPhoto(photo('places/a/photos/p1'), retry: true);
      await pumpEventQueue();
      expect(places.photoRequests, ['places/a/photos/p1', 'places/a/photos/p1']);
      expect(search.galleryFailed('places/a/photos/p1'), isFalse);
      expect(search.galleryPhoto('places/a/photos/p1'), isNotNull);
    });

    test('opening keeps the search photo first, with its own credit, and every details photo', () async {
      const credit = PhotoAuthor(name: 'Search Author');
      final first = Restaurant(placeId: 'a', name: 'Test Place a', photoName: 'places/a/photos/p0', photoAuthors: const [credit]);
      final places = FakePlaces((_) => [first])
        ..photo = ((_) => Uint8List.fromList([1]))
        ..detailsAnswer = (id) => PlaceDetails(placeId: id, photos: [photo('places/a/photos/p1'), photo('places/a/photos/p2')]);
      final search = CravingSearch(places: places);
      await search.start('tacos', here);
      await pumpEventQueue();
      expect(search.currentGallery.map((p) => p.name), ['places/a/photos/p0', 'places/a/photos/p1', 'places/a/photos/p2']);
      expect(search.currentGallery.first.authors.single.name, 'Search Author');
    });
  });

  group('gallery order and broken images (TASK-UI-4 review round 2)', () {
    DetailPhoto photo(String n) => DetailPhoto(name: n, authors: const [PhotoAuthor(name: 'Test Author')]);

    test('the order is fixed by names, not by what has loaded', () async {
      final gate = Completer<Uint8List?>();
      final first = Restaurant(placeId: 'a', name: 'Test Place a', photoName: 'places/a/photos/p0');
      final places = FakePlaces((_) => [first])
        ..photo = ((_) => gate.future)
        ..detailsAnswer = (id) => PlaceDetails(placeId: id, photos: [photo('places/a/photos/p1'), photo('places/a/photos/p0')]);
      final search = CravingSearch(places: places);
      await search.start('tacos', here);
      search.openDetails(); // details arrive before the search photo
      await pumpEventQueue();
      final before = search.currentGallery.map((p) => p.name).toList();
      gate.complete(Uint8List.fromList([1]));
      await pumpEventQueue();
      expect(before, ['places/a/photos/p0', 'places/a/photos/p1']); // search photo first even from later in the list
      expect(search.currentGallery.map((p) => p.name), before);
    });

    test('an unreadable image becomes a failure with Try again', () async {
      final places = FakePlaces((_) => [place('a')])..photo = ((_) => Uint8List.fromList([1]));
      final search = CravingSearch(places: places);
      await search.start('tacos', here);
      search.loadGalleryPhoto(photo('places/a/photos/p1'));
      await pumpEventQueue();
      expect(search.galleryPhoto('places/a/photos/p1'), isNotNull);
      search.galleryPhotoBroken('places/a/photos/p1');
      expect(search.galleryPhoto('places/a/photos/p1'), isNull);
      expect(search.galleryFailed('places/a/photos/p1'), isTrue);
      search.loadGalleryPhoto(photo('places/a/photos/p1'), retry: true);
      await pumpEventQueue();
      expect(places.photoRequests.length, 2);
      expect(search.galleryFailed('places/a/photos/p1'), isFalse);
    });
  });

  test('opening while the header photo downloads shares that download (review round 3)', () async {
    final gate = Completer<Uint8List?>();
    final first = Restaurant(placeId: 'a', name: 'Test Place a', photoName: 'places/a/photos/p0');
    final places = FakePlaces((_) => [first])
      ..photo = ((_) => gate.future)
      ..detailsAnswer = (id) => PlaceDetails(placeId: id, photos: [DetailPhoto(name: 'places/a/photos/p0', authors: const [PhotoAuthor(name: 'A')])]);
    final search = CravingSearch(places: places);
    await search.start('tacos', here);
    search.openDetails();
    await pumpEventQueue();
    search.loadGalleryPhoto(search.currentGallery.first);
    expect(places.photoRequests, ['places/a/photos/p0']); // no second download
    gate.complete(null); // the header download fails
    await pumpEventQueue();
    expect(search.galleryFailed('places/a/photos/p0'), isTrue);
    places.photo = (_) => Uint8List.fromList([1]);
    search.loadGalleryPhoto(search.currentGallery.first, retry: true);
    await pumpEventQueue();
    expect(places.photoRequests.length, 2);
    expect(search.galleryPhoto('places/a/photos/p0'), isNotNull);
    expect(search.galleryFailed('places/a/photos/p0'), isFalse);
  });

  test('the first details photo by the same authors as the search photo is that picture, shown once', () async {
    const credit = PhotoAuthor(name: 'Same Author');
    final first = Restaurant(placeId: 'a', name: 'Test Place a', photoName: 'places/a/photos/s0', photoAuthors: const [credit]);
    final places = FakePlaces((_) => [first])
      ..photo = ((_) => Uint8List.fromList([1]))
      ..detailsAnswer = (id) => PlaceDetails(placeId: id, photos: const [
            DetailPhoto(name: 'places/a/photos/d0', authors: [credit]),
            DetailPhoto(name: 'places/a/photos/d1', authors: [credit]),
            DetailPhoto(name: 'places/a/photos/d2', authors: [PhotoAuthor(name: 'Other')]),
          ]);
    final search = CravingSearch(places: places);
    await search.start('tacos', here);
    await pumpEventQueue();
    expect(search.currentGallery.map((p) => p.name), ['places/a/photos/s0', 'places/a/photos/d1', 'places/a/photos/d2']);
  });

  group('Cheaper and Closer mean "than the place shown" (TASK-006)', () {
    Restaurant priced(String id, {int? price, int? meters}) =>
        Restaurant(placeId: id, name: 'Test Place $id', latitude: 10.001, longitude: 20.001, priceLevel: price, distanceMeters: meters);

    test('Cheaper sends the shown price, Closer the shown distance; other words send neither', () async {
      var n = 0; // a new place each answer: places already shown are never shown again
      final places = FakePlaces((q) => [priced('p$n', price: n++ == 0 ? 2 : 1, meters: 1600)])..intent = {'textQuery': 'thai'};
      final search = CravingSearch(places: places);
      await search.start('thai', here);
      await search.refine('Cheaper');
      expect(places.thans.last, {'priceLevel': 2});
      await search.refine('closer');
      expect(places.thans.last, {'distanceMeters': 1600});
      await search.refine('no seafood');
      expect(places.thans.last, isNull);
    });

    test('a shown place without a price sends no price to beat', () async {
      final places = FakePlaces((q) => [priced('a', meters: 900)])..intent = {'textQuery': 'thai'};
      final search = CravingSearch(places: places);
      await search.start('thai', here);
      await search.refine('cheaper');
      expect(places.thans.last, isNull);
    });

    test('"nothing cheaper" is kept for the screen, and Try again sends the same request', () async {
      final places = FakePlaces((q) => q == 'thai' ? [priced('a', price: 2, meters: 1600)] : [])..intent = {'textQuery': 'thai'};
      final search = CravingSearch(places: places);
      await search.start('thai', here);
      places.nothing = 'cheaper';
      await search.refine('cheaper');
      expect(search.foundNothing, isTrue);
      expect(search.nothingRelative, 'cheaper');
      await search.retry();
      expect(places.thans.last, {'priceLevel': 2});
    });

    test('an older server that ignores the price to beat: places that are not cheaper are never shown', () async {
      var first = true;
      final places = FakePlaces((q) {
        if (first) {
          first = false;
          return [priced('a', price: 2, meters: 1600)];
        }
        return [priced('same', price: 2, meters: 500), priced('unknown', meters: 400)];
      })..intent = {'textQuery': 'thai'};
      places.compared = false; // an older server
      final search = CravingSearch(places: places);
      await search.start('thai', here);
      await search.refine('cheaper');
      expect(search.current, isNull);
      expect(search.nothingRelative, isNull, reason: 'an older server proves nothing about cheaper places');
      expect(search.noNewPlaces, isFalse, reason: 'the guest never saw those places');
      expect(search.relativeMiss, 'cheaper');
    });

    test("an older server's 'no new places' after Cheaper is not believed", () async {
      final places = FakePlaces((q) => q == 'thai' ? [priced('a', price: 2, meters: 1600)] : [])
        ..intent = {'textQuery': 'thai'}
        ..compared = false;
      final search = CravingSearch(places: places);
      await search.start('thai', here);
      places.noNewPlacesFlag = true;
      await search.refine('cheaper');
      expect(search.noNewPlaces, isFalse);
      expect(search.relativeMiss, 'cheaper');
    });

    test('an older server that ignores the distance to beat: only nearer places show', () async {
      var first = true;
      final places = FakePlaces((q) {
        if (first) {
          first = false;
          return [priced('a', price: 2, meters: 1600)];
        }
        return [priced('far', meters: 1700), priced('near', meters: 300)];
      })..intent = {'textQuery': 'thai'};
      final search = CravingSearch(places: places);
      await search.start('thai', here);
      await search.refine('closer');
      expect(search.current?.placeId, 'near');
      search.next();
      expect(search.current, isNull, reason: 'the farther place is never shown');
    });
  });
}
