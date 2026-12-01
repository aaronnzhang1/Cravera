import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';

import 'package:cravera/core/constants.dart';
import 'package:cravera/models/place_details.dart';
import 'package:cravera/models/restaurant.dart';
import 'package:cravera/services/location_service.dart';
import 'package:cravera/screens/home_screen.dart' show searchErrorText;
import 'package:cravera/services/places_service.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// Fictional data only. The network is faked with MockClient.

const near = SearchLocation(latitude: 37.0, longitude: -122.0, label: 'Near you');

Map<String, Object?> result({String placeId = 'fake-1', Map<String, Object?> overrides = const {}}) => {
      'placeId': placeId,
      'name': 'Test Noodle House',
      'address': '1 Example St, Testville',
      'cuisine': 'Ramen Restaurant',
      'priceLevel': 2,
      'rating': 4.4,
      'distanceMeters': 150,
      'photoName': 'places/$placeId/photos/abc',
      'latitude': 37.001,
      'longitude': -122.001,
      ...overrides,
    };

PlacesService serviceWith(MockClient client, {Duration timeout = PlacesService.defaultTimeout}) => PlacesService(
      publishableKey: 'sb_publishable_test',
      client: client,
      timeout: timeout,
    );

Future<PlacesSearchError?> errorFor(MockClient client) async {
  try {
    await serviceWith(client).search(query: 'ramen', near: near);
    return null;
  } on PlacesSearchException catch (e) {
    return e.error;
  }
}

void main() {
  group('understand (TASK-UI-4 two-step search)', () {
    const at = SearchLocation(latitude: 10, longitude: 20, label: 'Near you');
    const intent = {'textQuery': 'ramen', 'includedType': null, 'priceLevels': <int>[], 'distance': 'any', 'wants': <String>[], 'avoids': <String>[]};

    test('sends mode understand and reads the marked answer', () async {
      late Map<String, dynamic> sent;
      final service = serviceWith(MockClient((request) async {
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'mode': 'understand', 'intent': intent, 'understood': true}), 200);
      }));
      final answer = await service.understand(query: 'ramen', near: at, radiusMeters: 1000, excludePlaceIds: ['x']);
      expect(sent['mode'], 'understand');
      expect(sent['radiusMeters'], 1000, reason: 'an older server searching on this call uses the right radius');
      expect(sent['excludePlaceIds'], ['x']);
      expect(answer?.understood, isTrue);
      expect(answer?.intent?['textQuery'], 'ramen');
      expect(answer?.legacy, isNull);
    });

    test("an older server's whole search answer comes back as that answer", () async {
      final service = serviceWith(MockClient((request) async => http.Response(
            jsonEncode({
              'intent': intent,
              'results': [
                {'placeId': 'a', 'name': 'Test Place a', 'latitude': 10.0, 'longitude': 20.0, 'distanceMeters': 100},
              ],
            }),
            200,
          )));
      final answer = await service.understand(query: 'ramen', near: at);
      expect(answer?.legacy?.results.map((r) => r.placeId), ['a']);
      expect(answer?.intent, isNull);
    });

    test('any failure is null (the search then runs on its own)', () async {
      for (final status in [400, 401, 500, 502]) {
        final service = serviceWith(MockClient((request) async => http.Response('{}', status)));
        expect(await service.understand(query: 'ramen', near: at), isNull, reason: '$status');
      }
      final broken = serviceWith(MockClient((request) async => http.Response('not json', 200)));
      expect(await broken.understand(query: 'ramen', near: at), isNull);
      final offline = serviceWith(MockClient((request) async => throw http.ClientException('offline')));
      expect(await offline.understand(query: 'ramen', near: at), isNull);
    });

    test('search sends the understood intent and what is left of the wait', () async {
      late Map<String, dynamic> sent;
      final service = serviceWith(MockClient((request) async {
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'results': [], 'intent': intent}), 200);
      }));
      await service.search(query: 'ramen', near: at, intent: intent, timeLeft: const Duration(seconds: 9));
      expect(sent['intent'], intent);
      expect(sent['budgetMs'], 9000);
      expect(sent['closestOk'], isTrue, reason: 'this app shows "closest matches" (TASK-006)');
    });
  });

  detailsTests();
  test('a long refined craving sends its most recent part, within the limit', () {
    final long = '${'tacos ' * 40}no seafood please';
    final sent = recentCraving(long);
    expect(sent.length, lessThanOrEqualTo(CravingLimits.maxQuery));
    expect(sent.endsWith('no seafood please'), isTrue);
    expect(sent.startsWith(' '), isFalse);
    expect(recentCraving('  ramen '), 'ramen');
  });

  group('request', () {
    test('posts the query and location to the function with the publishable key', () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(jsonEncode({'results': []}), 200);
      });
      await serviceWith(client).search(query: 'ramen', near: near, radiusMeters: 3000);

      expect(sent.method, 'POST');
      expect(sent.url, PlacesService.endpoint);
      expect(sent.headers['apikey'], 'sb_publishable_test');
      expect(jsonDecode(sent.body), {'query': 'ramen', 'latitude': 37.0, 'longitude': -122.0, 'radiusMeters': 3000, 'closestOk': true});
    });

    test('leaves the radius out when none is given, so the server default applies', () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(jsonEncode({'results': []}), 200);
      });
      await serviceWith(client).search(query: 'ramen', near: near);
      expect((jsonDecode(sent.body) as Map).containsKey('radiusMeters'), isFalse);
    });

    test('sends the previous intent and local hour when given', () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(jsonEncode({'results': [], 'intent': {'textQuery': 'cheap tacos'}}), 200);
      });
      final answer = await serviceWith(client).search(
        query: 'cheaper',
        near: near,
        previousIntent: {'textQuery': 'tacos'},
        localHour: 22,
      );
      final body = jsonDecode(sent.body) as Map;
      expect(body['query'], 'cheaper');
      expect(body['previousIntent'], {'textQuery': 'tacos'});
      expect(body['localHour'], 22);
      expect(answer.intent, {'textQuery': 'cheap tacos'});
    });
  });

  group('parsing', () {
    test('maps every field from the response', () {
      final [r] = PlacesService.parseResults(jsonEncode({'results': [result()]}));
      expect(r.placeId, 'fake-1');
      expect(r.name, 'Test Noodle House');
      expect(r.address, '1 Example St, Testville');
      expect(r.cuisine, 'Ramen Restaurant');
      expect(r.priceLevel, 2);
      expect(r.rating, 4.4);
      expect(r.distanceMeters, 150);
      expect(r.photoName, 'places/fake-1/photos/abc');
      expect(r.latitude, 37.001);
      expect(r.longitude, -122.001);
      expect(r.photoUrl, isNull);
    });

    test('keeps Google\'s hours only when they are well formed', () {
      final [good, bad] = PlacesService.parseResults(jsonEncode({
        'results': [
          {...result(), 'closesAt': '2026-06-02T06:00:00Z', 'dayEndsAt': '2026-06-02T07:00:00Z', 'hoursToday': '11:00 AM – 11:00 PM', 'hoursDate': '2026-06-01', 'closesLocal': '2026-06-01T23:00'},
          {...result(), 'placeId': 'fake-2', 'closesAt': 'soon', 'dayEndsAt': 'tonight', 'hoursToday': 'x' * 61, 'hoursDate': 'Monday', 'closesLocal': '11 PM'},
        ],
      }));
      expect(good.closesAt, DateTime.utc(2026, 6, 2, 6));
      expect(good.dayEndsAt, DateTime.utc(2026, 6, 2, 7));
      expect(good.hoursToday, '11:00 AM – 11:00 PM');
      expect(good.hoursDate, '2026-06-01');
      expect(good.closesLocal, '2026-06-01T23:00');
      expect(bad.closesAt, isNull);
      expect(bad.dayEndsAt, isNull);
      expect(bad.hoursToday, isNull);
      expect(bad.hoursDate, isNull);
      expect(bad.closesLocal, isNull);
    });

    test('keeps the photo author, and only an https author link', () {
      final [a, b] = PlacesService.parseResults(jsonEncode({
        'results': [
          result(placeId: 'a', overrides: {'photoAuthor': 'Test Photographer', 'photoAuthorUri': 'https://maps.google.com/maps/contrib/fake'}),
          result(placeId: 'b', overrides: {'photoAuthor': 'Test Photographer', 'photoAuthorUri': 'javascript:alert(1)'}),
        ],
      }));
      expect(a.photoAuthor, 'Test Photographer');
      expect(a.photoAuthorUri, 'https://maps.google.com/maps/contrib/fake');
      expect(b.photoAuthorUri, isNull);
    });

    test('keeps every photo author and the photo Maps link, only from safe hosts', () {
      final [a, b] = PlacesService.parseResults(jsonEncode({
        'results': [
          result(placeId: 'a', overrides: {
            'photoAuthors': [
              {'name': 'Test Photographer', 'uri': 'https://maps.google.com/maps/contrib/fake', 'avatarUri': 'https://lh3.googleusercontent.com/a/fake'},
              {'name': ' ', 'uri': 'https://x.example'},
              {'name': 'Second Tester', 'avatarUri': 'https://evil.example/avatar.png'},
              {'name': 'Third Tester'},
              {'name': 'Fourth Tester'},
            ],
            'photoMapsUri': 'https://www.google.com/maps/place//data=fake',
          }),
          result(placeId: 'b', overrides: {
            'photoAuthor': 'Old Server Tester',
            'photoMapsUri': 'https://google.com.evil.example/maps',
          }),
        ],
      }));
      // Every named author is kept (Google requires crediting all of them).
      expect(a.photoCredits.map((p) => p.name), ['Test Photographer', 'Second Tester', 'Third Tester', 'Fourth Tester']);
      expect(a.photoCredits.first.avatarUri, 'https://lh3.googleusercontent.com/a/fake');
      expect(a.photoCredits[1].avatarUri, isNull);
      expect(a.photoMapsUri, 'https://www.google.com/maps/place//data=fake');
      // An older server sends one author; a non-Google Maps link is dropped.
      expect(b.photoCredits.map((p) => p.name), ['Old Server Tester']);
      expect(b.photoMapsUri, isNull);
    });

    test("the needs check is kept only in the server's exact shape (TASK-012)", () {
      final [a, b] = PlacesService.parseResults(jsonEncode({
        'results': [
          result(placeId: 'a', overrides: {
            'checked': [
              {'need': 'outdoorSeating', 'state': 'yes', 'text': 'Outdoor seating: yes, per Google'},
              {'need': 'takeout', 'state': 'no', 'text': 'Takeout: no, per Google'},
              {'need': 'servesWine', 'state': 'unknown', 'text': "Wine: Google doesn't say"},
              // a sentence that says something other than its state
              {'need': 'delivery', 'state': 'no', 'text': 'Delivery: yes, per Google'},
              // a state this app doesn't know, free text, markup, a missing part, not an object
              {'need': 'delivery', 'state': 'maybe', 'text': 'Delivery: yes, per Google'},
              {'need': 'delivery', 'state': 'yes', 'text': 'Free delivery today only!'},
              {'need': 'delivery', 'state': 'yes', 'text': '<b>Delivery</b>: yes, per Google'},
              {'need': 'delivery', 'state': 'yes', 'text': 'Delivery 24/7: yes, per Google'},
              {'need': 'delivery', 'state': 'yes'},
              {'state': 'yes', 'text': 42},
              'Delivery: yes, per Google',
            ],
          }),
          result(placeId: 'b'),
        ],
      }));
      expect(a.checkedNeeds.map((n) => (n.text, n.state)), [
        ('Outdoor seating: yes, per Google', NeedState.yes),
        ('Takeout: no, per Google', NeedState.no),
        ("Wine: Google doesn't say", NeedState.unknown),
      ]);
      expect(b.checkedNeeds, isEmpty, reason: 'a server built before TASK-012 sends none');
      final many = PlacesService.parseResults(jsonEncode({
        'results': [
          result(placeId: 'c', overrides: {
            'checked': [for (var i = 0; i < 12; i++) {'state': 'yes', 'text': 'Takeout: yes, per Google'}],
          }),
        ],
      }));
      expect(many.single.checkedNeeds, hasLength(8));
      expect(PlacesService.parseResults(jsonEncode({'results': [result(placeId: 'd', overrides: {'checked': 'yes'})]})).single.checkedNeeds, isEmpty);
    });

    test('keeps only short plain reasons; none by default', () {
      final [a, b] = PlacesService.parseResults(jsonEncode({
        'results': [
          result(placeId: 'a', overrides: {'reasons': ['In your price range', 42, '', 'x' * 31, 'Close by', 'a', 'b', 'c']}),
          result(placeId: 'b'),
        ],
      }));
      expect(a.reasons, ['In your price range', 'Close by', 'a', 'b']);
      expect(b.reasons, isEmpty);
    });

    test('reads the intent object, or null', () {
      expect(PlacesService.parseIntent(jsonEncode({'results': [], 'intent': {'textQuery': 'tacos'}})), {'textQuery': 'tacos'});
      expect(PlacesService.parseIntent(jsonEncode({'results': [], 'intent': 'tacos'})), isNull);
      expect(PlacesService.parseIntent(jsonEncode({'results': []})), isNull);
      // "No new places" only when the server says exactly true (TASK-005).
      expect(PlacesService.parseNoNewPlaces(jsonEncode({'results': [], 'noNewPlaces': true})), isTrue);
      expect(PlacesService.parseNoNewPlaces(jsonEncode({'results': [], 'noNewPlaces': 'yes'})), isFalse);
      expect(PlacesService.parseNoNewPlaces(jsonEncode({'results': []})), isFalse);
      expect(PlacesService.parseNoNewPlaces('not json'), isFalse);
      // "Only the closest" only when the server says exactly false (TASK-006).
      expect(PlacesService.parseMatched(jsonEncode({'results': [], 'matched': false})), isFalse);
      expect(PlacesService.parseMatched(jsonEncode({'results': [], 'matched': 'no'})), isTrue);
      expect(PlacesService.parseMatched(jsonEncode({'results': []})), isTrue);
      expect(PlacesService.parseMatched('not json'), isTrue);
    });

    test('keeps the server order', () {
      final list = PlacesService.parseResults(jsonEncode({
        'results': [result(placeId: 'b'), result(placeId: 'a'), result(placeId: 'c')],
      }));
      expect(list.map((r) => r.placeId), ['b', 'a', 'c']);
    });

    test('missing optional fields stay null, never demo data', () {
      final [r] = PlacesService.parseResults(jsonEncode({
        'results': [
          result(overrides: {'address': null, 'cuisine': null, 'priceLevel': null, 'rating': null, 'photoName': null}),
        ],
      }));
      expect([r.address, r.cuisine, r.priceLevel, r.rating, r.photoName], everyElement(isNull));
    });

    test('skips entries without an ID, name or location', () {
      final list = PlacesService.parseResults(jsonEncode({
        'results': [
          result(placeId: 'no-name', overrides: {'name': ''}),
          result(placeId: 'no-lat', overrides: {'latitude': null}),
          result(overrides: {'placeId': null}),
          result(placeId: 'bad-lat', overrides: {'latitude': 91}),
          result(placeId: 'bad-lng', overrides: {'longitude': -181}),
          'not an object',
          result(placeId: 'ok'),
        ],
      }));
      expect(list.map((r) => r.placeId), ['ok']);
    });

    test('a list where every row is broken is a server error, not "no matches"', () {
      expect(
        () => PlacesService.parseResults(jsonEncode({
          'results': [result(overrides: {'name': null}), result(overrides: {'latitude': 200})],
        })),
        throwsA(isA<PlacesSearchException>().having((e) => e.error, 'error', PlacesSearchError.server)),
      );
    });

    test('accepts whole numbers where decimals are expected', () {
      final [r] = PlacesService.parseResults(jsonEncode({
        'results': [result(overrides: {'rating': 4, 'latitude': 37, 'distanceMeters': 150.6})],
      }));
      expect(r.rating, 4.0);
      expect(r.latitude, 37.0);
      expect(r.distanceMeters, 151);
    });

    test('an empty result list is not an error', () async {
      final client = MockClient((_) async => http.Response(jsonEncode({'results': []}), 200));
      expect((await serviceWith(client).search(query: 'ramen', near: near)).results, isEmpty);
    });

    test('broken UTF-8 in a 200 answer is a server error', () async {
      final client = MockClient((_) async => http.Response.bytes([0x7b, 0xff, 0xfe, 0x7d], 200,
          headers: {'content-type': 'application/json; charset=utf-8'}));
      expect(await errorFor(client), PlacesSearchError.server);
    });

    test('a malformed body is a server error', () async {
      expect(await errorFor(MockClient((_) async => http.Response('not json', 200))), PlacesSearchError.server);
      expect(await errorFor(MockClient((_) async => http.Response('{"oops":1}', 200))), PlacesSearchError.server);
    });
  });

  group('failures', () {
    test('maps status codes to errors the screen can explain', () async {
      Future<PlacesSearchError?> forStatus(int code) =>
          errorFor(MockClient((_) async => http.Response('{"error":"x"}', code)));
      expect(await forStatus(400), PlacesSearchError.rejected);
      expect(await forStatus(401), PlacesSearchError.notConfigured);
      expect(await forStatus(502), PlacesSearchError.server);
      expect(await forStatus(500), PlacesSearchError.server);
      expect(await forStatus(503), PlacesSearchError.server, reason: 'the rate limiter failing closed is "try again"');
    });

    test('a rate-limited search says which limit: this connection for a few minutes, or everyone for the day', () async {
      Future<PlacesSearchError?> forBody(String body) => errorFor(MockClient((_) async => http.Response(body, 429)));
      expect(await forBody('{"error":"Too many requests. Try again in a few minutes.","limit":"client"}'), PlacesSearchError.tooMany);
      expect(await forBody('{"error":"Cravera has reached today\'s limit. Try again tomorrow.","limit":"daily"}'), PlacesSearchError.dailyLimit);
      expect(await forBody('{"error":"x"}'), PlacesSearchError.tooMany, reason: 'no reason given: the shorter wait');
      expect(await forBody('not json'), PlacesSearchError.tooMany);
      expect(searchErrorText(PlacesSearchError.tooMany).$2, 'Wait a few minutes, then try again.');
      expect(searchErrorText(PlacesSearchError.dailyLimit).$2, 'Try again tomorrow.');
    });

    test('a redirect is never followed and counts as a server error', () async {
      for (final code in [301, 302, 307, 308]) {
        final requests = <http.BaseRequest>[];
        final client = MockClient((request) async {
          requests.add(request);
          return http.Response('', code, headers: {'location': 'https://elsewhere.example/collect'});
        });
        expect(await errorFor(client), PlacesSearchError.server, reason: '$code');
        expect(requests, hasLength(1), reason: '$code');
        expect(requests.single.followRedirects, isFalse, reason: '$code');
      }
    });

    test('no connection is a network error', () async {
      final client = MockClient((_) async => throw http.ClientException('offline'));
      expect(await errorFor(client), PlacesSearchError.network);
    });

    test('no answer in time is a network error', () async {
      final never = Completer<http.Response>();
      final service = serviceWith(MockClient((_) => never.future), timeout: const Duration(milliseconds: 20));
      await expectLater(
        service.search(query: 'ramen', near: near),
        throwsA(isA<PlacesSearchException>().having((e) => e.error, 'error', PlacesSearchError.network)),
      );
    });
  });

  group('photos', () {
    const name = 'places/fake-1/photos/AbC_123';

    test('asks the photo function and returns a Google image link', () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(jsonEncode({'photoUri': 'https://lh3.googleusercontent.com/p/fake=s800'}), 200);
      });
      final url = await serviceWith(client).photoUrl(name);
      expect(url, 'https://lh3.googleusercontent.com/p/fake=s800');
      expect(sent.url, PlacesService.photoEndpoint);
      expect(sent.headers['apikey'], 'sb_publishable_test');
      expect(jsonDecode(sent.body), {'photoName': name});
      expect(sent.followRedirects, isFalse);
    });

    test('anything unexpected is just "no photo"', () async {
      Future<String?> answer(http.Response response) =>
          serviceWith(MockClient((_) async => response)).photoUrl(name);
      expect(await answer(http.Response(jsonEncode({'photoUri': 'https://evil.example/x'}), 200)), isNull);
      expect(await answer(http.Response(jsonEncode({'photoUri': 'http://lh3.googleusercontent.com/x'}), 200)), isNull);
      expect(await answer(http.Response('{"error":"x"}', 502)), isNull);
      expect(await answer(http.Response('not json', 200)), isNull);
      expect(await serviceWith(MockClient((_) async => throw http.ClientException('offline'))).photoUrl(name), isNull);
    });

    const link = 'https://lh3.googleusercontent.com/p/fake=s800';

    /// First answers the photo function with [link], then the image request with [image].
    MockClient photoServer(http.Response image, List<http.BaseRequest> requests) => MockClient((request) async {
          requests.add(request);
          if (request.url == PlacesService.photoEndpoint) {
            return http.Response(jsonEncode({'photoUri': link}), 200);
          }
          return image;
        });

    test('downloads the image itself from the Google link', () async {
      final requests = <http.BaseRequest>[];
      final bytes = await serviceWith(photoServer(
        http.Response.bytes([1, 2, 3], 200, headers: {'content-type': 'image/jpeg'}),
        requests,
      )).photoBytes(name);
      expect(bytes, [1, 2, 3]);
      expect(requests.map((r) => r.url.toString()), [PlacesService.photoEndpoint.toString(), link]);
      expect(requests.last.followRedirects, isFalse);
    });

    test('avatars load only from Google\'s image host, without redirects', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient((request) async {
        requests.add(request);
        return http.Response.bytes([4, 5], 200, headers: {'content-type': 'image/png'});
      });
      expect(await serviceWith(client).avatarBytes('https://evil.example/a.png'), isNull);
      expect(await serviceWith(client).avatarBytes('http://lh3.googleusercontent.com/a'), isNull);
      expect(requests, isEmpty);
      expect(await serviceWith(client).avatarBytes('https://lh3.googleusercontent.com/a/fake'), [4, 5]);
      expect(requests.single.followRedirects, isFalse);
    });

    test('a redirect from the image host is never followed', () async {
      final requests = <http.BaseRequest>[];
      final bytes = await serviceWith(photoServer(
        http.Response('', 302, headers: {'location': 'https://elsewhere.example/collect'}),
        requests,
      )).photoBytes(name);
      expect(bytes, isNull);
      expect(requests, hasLength(2), reason: 'no request to the redirect target');
      expect(requests.any((r) => r.url.host == 'elsewhere.example'), isFalse);
    });

    test('not an image, empty, or too large is "no photo"', () async {
      Future<Uint8List?> bytesFor(http.Response image) => serviceWith(photoServer(image, [])).photoBytes(name);
      expect(await bytesFor(http.Response('<html>', 200, headers: {'content-type': 'text/html'})), isNull);
      expect(await bytesFor(http.Response.bytes([], 200, headers: {'content-type': 'image/jpeg'})), isNull);
      expect(
        await bytesFor(http.Response.bytes(
          Uint8List(PlacesService.maxPhotoBytes + 1),
          200,
          headers: {'content-type': 'image/jpeg'},
        )),
        isNull,
      );
    });

    test('an endless image with no size stops being read just past the limit', () async {
      var sent = 0;
      final endless = StreamController<List<int>>();
      void pump() {
        // Feed 256 KB chunks until the reader cancels.
        if (endless.isClosed || endless.isPaused) return;
        endless.add(Uint8List(256 * 1024));
        sent += 256 * 1024;
        if (sent < 100 * 1024 * 1024) scheduleMicrotask(pump);
      }

      endless.onListen = pump;
      endless.onResume = pump;
      var cancelled = false;
      endless.onCancel = () => cancelled = true;
      final client = MockClient.streaming((request, body) async {
        if (request.url == PlacesService.photoEndpoint) {
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode({'photoUri': link}))), 200);
        }
        return http.StreamedResponse(endless.stream, 200, headers: {'content-type': 'image/jpeg'});
      });

      expect(await serviceWith(client).photoBytes(name), isNull);
      expect(cancelled, isTrue, reason: 'the download is stopped');
      // A few chunks may already be in flight when it cancels; it must stop near the limit, not read 100 MB.
      expect(sent, lessThan(PlacesService.maxPhotoBytes + 1024 * 1024), reason: 'not read to the end');
    });

    test('a declared size over the limit is refused before reading', () async {
      var bodyRead = false;
      final client = MockClient.streaming((request, body) async {
        if (request.url == PlacesService.photoEndpoint) {
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode({'photoUri': link}))), 200);
        }
        final image = StreamController<List<int>>(onListen: () => bodyRead = true);
        return http.StreamedResponse(image.stream, 200,
            contentLength: PlacesService.maxPhotoBytes + 1, headers: {'content-type': 'image/jpeg'});
      });
      expect(await serviceWith(client).photoBytes(name), isNull);
      expect(bodyRead, isTrue, reason: 'the stream is drained to free the connection, but nothing is kept');
    });

    test('a name that is not a Places photo name is never sent', () async {
      var calls = 0;
      final service = serviceWith(MockClient((_) async {
        calls++;
        return http.Response('{}', 200);
      }));
      expect(await service.photoUrl('places/x/reviews/y'), isNull);
      expect(await service.photoUrl('https://evil.example/places/x/photos/y'), isNull);
      expect(calls, 0);
    });
  });

  group('configuration', () {
    test('the endpoint is fixed to Cravera\'s project over HTTPS', () {
      expect(PlacesService.endpoint.scheme, 'https');
      expect(PlacesService.endpoint.toString(), '${AppConstants.supabaseUrl}/functions/v1/places-search');
    });

    test('a SUPABASE_URL in .env cannot redirect the search', () async {
      dotenv.loadFromString(
        envString: 'SUPABASE_URL=https://otherproject.supabase.co\nSUPABASE_PUBLISHABLE_KEY=sb_publishable_test',
      );
      final hosts = <String>[];
      final service = PlacesService.fromEnv(
        client: MockClient((request) async {
          hosts.add(request.url.host);
          return http.Response(jsonEncode({'results': []}), 200);
        }),
      );
      await service!.search(query: 'ramen', near: near);
      expect(hosts, [Uri.parse(AppConstants.supabaseUrl).host]);
      dotenv.clean();
    });

    test('close() leaves an injected client open', () {
      final client = _ClosingClient();
      PlacesService(publishableKey: 'k', client: client).close();
      expect(client.closed, isFalse);
    });

    test('fromEnv returns null when .env was never loaded', () {
      expect(PlacesService.fromEnv(), isNull);
    });

    test('fromEnv needs a non-empty publishable key', () {
      PlacesService? withEnv(String env) {
        dotenv.loadFromString(envString: env, isOptional: true);
        return PlacesService.fromEnv();
      }

      expect(withEnv('SUPABASE_PUBLISHABLE_KEY= sb_publishable_test ')?.publishableKey, 'sb_publishable_test');
      expect(withEnv('SUPABASE_PUBLISHABLE_KEY='), isNull);
      expect(withEnv('OTHER=1'), isNull);
      dotenv.clean();
    });
  });
}

/// Records whether close() was called.
class _ClosingClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => throw UnimplementedError();

  @override
  void close() => closed = true;
}

/// TASK-UI-4: details requests.
void detailsTests() {
  group('details (TASK-UI-4)', () {
    test('posts only the place ID to place-details with the publishable key, and reads the answer', () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(
          jsonEncode({
            'placeId': 'fake-1',
            'photos': [
              {'name': 'places/fake-1/photos/p1', 'authors': [{'name': 'Test Author'}]},
              {'name': 'places/fake-1/photos/p2', 'authors': []},
            ],
            'reviews': [
              {'authorName': 'Test Reviewer', 'text': 'Fictional review', 'rating': 5},
              {'authorName': 'No Text'},
            ],
            'editorialSummary': 'Fictional summary',
            'reviewSummary': {'text': 'People like it.', 'disclosure': 'Summarized with Gemini'},
            'websiteUri': 'https://example.com',
            'attributes': {'takeout': true, 'delivery': false, 'odd': 'yes'},
          }),
          200,
        );
      });
      final d = await serviceWith(client).details('fake-1');
      expect(sent.url, PlacesService.detailsEndpoint);
      expect(sent.headers['apikey'], 'sb_publishable_test');
      expect(jsonDecode(sent.body), {'placeId': 'fake-1'});
      expect(d!.photos.map((p) => p.name), ['places/fake-1/photos/p1']);
      expect(d.reviews.single.authorName, 'Test Reviewer');
      expect(d.reviews.single.rating, 5);
      expect(d.editorialSummary, 'Fictional summary');
      expect(d.reviewSummary, 'People like it.');
      expect(d.reviewSummaryDisclosure, 'Summarized with Gemini');
      expect(d.attributes, {'takeout': true, 'delivery': false});
    });

    test("the take's two notes are read; an older server's single note still is (TASK-008)", () {
      PlaceDetails read(Object? take) => PlaceDetails.fromJson({'placeId': 'fake-1', 'take': take}, 'fake-1')!;

      final both = read({
        'text': 'A fictional noodle bar. It has the broth you asked for.',
        'source': 'ai',
        'whatItIs': 'A fictional noodle bar.',
        'whyItSuitsYou': 'It has the broth you asked for.',
      });
      expect(both.take, 'A fictional noodle bar. It has the broth you asked for.');
      expect(both.takeWhatItIs, 'A fictional noodle bar.');
      expect(both.takeWhy, 'It has the broth you asked for.');
      expect(both.takeIsAi, isTrue);
      expect(both.takeNotMentioned, isEmpty);
      expect(both.takeMentioned, isEmpty);
      expect(both.takeMore, isFalse);

      // What the server's code says it can't confirm: single words only.
      final unsure = read({
        'text': 'A fictional noodle bar.',
        'whatItIs': 'A fictional noodle bar.',
        'notMentioned': ['vegan', 'quiet', 'two words', 7, '', 'has1digit', "kids'", 'crème', 'x' * 25],
        'mentioned': ['peanuts', '<b>', 'dog'],
      });
      expect(unsure.takeNotMentioned, ['vegan', 'quiet', "kids'", 'crème']);
      expect(unsure.takeMentioned, ['peanuts', 'dog']);
      expect(unsure.takeMore, isFalse);

      // Google's own answers (TASK-012): only the server's sentence for a yes or a no.
      final answered = read({
        'text': 'A fictional noodle bar.',
        'whatItIs': 'A fictional noodle bar.',
        'perGoogle': ['Delivery: no, per Google', 'Vegetarian options: yes, per Google', "Wine: Google doesn't say", 'Delivery: free today', '<b>Takeout</b>: yes, per Google', 7],
      });
      expect(answered.takePerGoogle, ['Delivery: no, per Google', 'Vegetarian options: yes, per Google']);
      expect(read({'text': 'A fictional noodle bar.', 'perGoogle': ['Delivery: no, per Google']}).takePerGoogle, isEmpty);
      expect(both.takePerGoogle, isEmpty);

      // The server says a list was cut, or this app cuts one itself: never silently.
      Map<String, dynamic> listed(Object? notMentioned, {Object? more}) =>
          {'text': 'A fictional noodle bar.', 'whatItIs': 'A fictional noodle bar.', 'notMentioned': notMentioned, 'more': more};
      expect(read(listed(['vegan'], more: true)).takeMore, isTrue);
      expect(read(listed(['vegan'], more: 'yes')).takeMore, isFalse);
      final nine = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i'];
      expect(read(listed(nine)).takeNotMentioned, nine.take(8));
      expect(read(listed(nine)).takeMore, isTrue);
      expect(read({'text': 'A fictional noodle bar.', 'mentioned': ['vegan'], 'more': true}).takeMentioned, isEmpty);
      expect(read({'text': 'A fictional noodle bar.', 'mentioned': ['vegan'], 'more': true}).takeMore, isFalse);
      // Without the notes it belongs to, the list is not shown.
      expect(read({'text': 'A fictional noodle bar.', 'notMentioned': ['vegan']}).takeNotMentioned, isEmpty);
      expect(read({'text': 'A fictional noodle bar.', 'whatItIs': 'A fictional noodle bar.', 'notMentioned': 'vegan'}).takeNotMentioned, isEmpty);

      // From Saved, or when the server had no checked note: only "What it is".
      final one = read({'text': 'A fictional noodle bar.', 'source': 'template', 'whatItIs': 'A fictional noodle bar.', 'whyItSuitsYou': null});
      expect(one.takeWhatItIs, 'A fictional noodle bar.');
      expect(one.takeWhy, isNull);
      expect(one.takeIsAi, isFalse);

      // A server built before TASK-008 sends one note.
      final old = read({'text': 'A fictional noodle bar.', 'source': 'ai'});
      expect(old.take, 'A fictional noodle bar.');
      expect(old.takeWhatItIs, isNull);
      expect(old.takeWhy, isNull);

      // Malformed notes are left out; "Why it suits you" never stands alone.
      final odd = read({'text': 'A fictional noodle bar.', 'whatItIs': 7, 'whyItSuitsYou': 'It has the broth you asked for.'});
      expect(odd.takeWhatItIs, isNull);
      expect(odd.takeWhy, isNull);
      expect(read({'whatItIs': ' ', 'whyItSuitsYou': ['x']}).take, isNull);
      // The notes without the joined text still show.
      expect(read({'whatItIs': 'A fictional noodle bar.'}).take, 'A fictional noodle bar.');
      expect(read('A fictional noodle bar.').take, isNull);
    });

    test('any failure, or an answer for another place, is null; bad IDs are never sent', () async {
      var calls = 0;
      Future<PlaceDetails?> with_(http.Response r) =>
          serviceWith(MockClient((_) async { calls++; return r; })).details('fake-1');
      expect(await with_(http.Response('', 502)), isNull);
      expect(await with_(http.Response('not json', 200)), isNull);
      expect(await with_(http.Response(jsonEncode({'placeId': 'other'}), 200)), isNull);
      final before = calls;
      expect(await serviceWith(MockClient((_) async { calls++; return http.Response('{}', 200); })).details('a/b'), isNull);
      expect(calls, before);
    });
  });

  group('suggestions (TASK-009a)', () {
    const session = '00000000-0000-4000-8000-000000000001';

    test('a session token is a version 4 UUID, new each time', () {
      final a = PlacesService.newSessionToken();
      final b = PlacesService.newSessionToken();
      expect(a, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      expect(a, isNot(b));
    });

    test('suggestions: the words, the session token and the search area go to our function; rows are parsed strictly', () async {
      late http.Request sent;
      final service = serviceWith(MockClient((request) async {
        sent = request;
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'suggestions': [
              {'placeId': 'fake-place-1', 'title': ' 1 Example Street ', 'subtitle': 'Exampleville, Testland'},
              {'placeId': 'fake-place-2', 'title': 'Example Square', 'subtitle': ''},
              {'placeId': 'bad id!', 'title': 'Bad'},
              {'placeId': 'fake-place-3', 'title': '  '},
              {'placeId': 7, 'title': 'Not a string id'},
              'nonsense',
            ],
          })),
          200,
        );
      }));
      final found = await service.suggestPlaces(
        '  1 example st ',
        sessionToken: session,
        near: const SearchLocation(latitude: 37.774929, longitude: -122.419416, label: 'Near you'),
      );
      expect(sent.url, PlacesService.suggestEndpoint);
      expect(sent.url.path, endsWith('/functions/v1/place-suggest'));
      expect(sent.headers['apikey'], isNotEmpty);
      expect(sent.followRedirects, isFalse);
      expect(jsonDecode(sent.body), {
        'input': '1 example st',
        'sessionToken': session,
        'near': {'latitude': 37.8, 'longitude': -122.4},
      });
      expect(sent.body, isNot(contains('37.77')), reason: 'the exact location never leaves the phone for suggestions');
      expect(sent.body, isNot(contains('122.41')));
      expect(found!.map((s) => (s.placeId, s.title, s.subtitle)), [
        ('fake-place-1', '1 Example Street', 'Exampleville, Testland'),
        ('fake-place-2', 'Example Square', null),
      ]);
    });

    test('suggestions: too short or too long asks nothing; any failure is null, never an error', () async {
      var calls = 0;
      final counting = serviceWith(MockClient((_) async {
        calls++;
        return http.Response('{"suggestions":[]}', 200);
      }));
      expect(await counting.suggestPlaces('ab', sessionToken: session), isNull);
      expect(await counting.suggestPlaces('x' * 121, sessionToken: session), isNull);
      expect(calls, 0);
      expect(await counting.suggestPlaces('abc', sessionToken: session), isEmpty);

      for (final response in [
        http.Response('{"error":"Too many requests. Try again in a few minutes.","limit":"client"}', 429),
        http.Response('{"error":"Not available right now. Try again."}', 503),
        http.Response('', 502),
        http.Response('not json', 200),
        http.Response('{"suggestions":"nope"}', 200),
        http.Response('[]', 200),
      ]) {
        expect(await serviceWith(MockClient((_) async => response)).suggestPlaces('example', sessionToken: session), isNull,
            reason: '${response.statusCode} ${response.body}');
      }
      expect(await serviceWith(MockClient((_) async => throw http.ClientException('offline'))).suggestPlaces('example', sessionToken: session), isNull);
    });

    test('a pick: its ID and the session token go to our function; only a real spot comes back', () async {
      late http.Request sent;
      final service = serviceWith(MockClient((request) async {
        sent = request;
        return http.Response.bytes(
            utf8.encode(jsonEncode({'latitude': 37.7749, 'longitude': -122.4194, 'address': '1 Example Street, Exampleville, Testland'})), 200);
      }));
      final spot = await service.resolveSuggestion('fake-place-1', sessionToken: session);
      expect(jsonDecode(sent.body), {'mode': 'resolve', 'placeId': 'fake-place-1', 'sessionToken': session});
      expect(spot, (latitude: 37.7749, longitude: -122.4194, address: '1 Example Street, Exampleville, Testland'));

      var calls = 0;
      final counting = serviceWith(MockClient((_) async {
        calls++;
        return http.Response('{}', 200);
      }));
      expect(await counting.resolveSuggestion('../etc', sessionToken: session), isNull);
      expect(calls, 0, reason: 'only place IDs are sent');

      for (final body in ['{}', '{"latitude":"37","longitude":-122}', '{"latitude":95,"longitude":0}', '{"latitude":0,"longitude":181}', 'not json', '[]']) {
        expect(await serviceWith(MockClient((_) async => http.Response(body, 200))).resolveSuggestion('fake-place-1', sessionToken: session), isNull,
            reason: body);
      }
      expect(await serviceWith(MockClient((_) async => http.Response('', 404))).resolveSuggestion('fake-place-1', sessionToken: session), isNull);
      final noAddress = await serviceWith(MockClient((_) async => http.Response('{"latitude":1,"longitude":2,"address":null}', 200)))
          .resolveSuggestion('fake-place-1', sessionToken: session);
      expect(noAddress, (latitude: 1.0, longitude: 2.0, address: null));
    });
  });
}
