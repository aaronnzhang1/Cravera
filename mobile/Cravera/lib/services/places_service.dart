import 'dart:async' show Completer, StreamSubscription, TimeoutException, unawaited;
import 'dart:typed_data' show BytesBuilder, Uint8List;
import 'dart:convert';
import 'dart:math' show Random;

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;

import '../core/constants.dart';
import '../models/place_details.dart';
import '../models/restaurant.dart';
import 'location_service.dart';
import 'saved_hub.dart' show SavedBasics, SavedHours;

/// What went wrong with a search, so the screen can say something useful.
/// One of Google's suggestions for a place being typed (TASK-009a). Every
/// word is Google's: [title] is the place or street, [subtitle] where it is.
class PlaceSuggestion {
  final String placeId;
  final String title;
  final String? subtitle;
  const PlaceSuggestion({required this.placeId, required this.title, this.subtitle});
}

enum PlacesSearchError {
  /// The app has no Supabase URL or key, or the server rejected the key.
  notConfigured,

  /// No connection, or no answer in time.
  network,

  /// The search function or Google failed.
  server,

  /// The server refused the request as invalid (a bug on our side).
  rejected,

  /// Too many requests from this phone's connection in a few minutes (429).
  tooMany,

  /// Cravera's limit for the day, for everyone, is used up (429).
  dailyLimit,
}

class PlacesSearchException implements Exception {
  final PlacesSearchError error;
  const PlacesSearchException(this.error);

  @override
  String toString() => 'PlacesSearchException($error)';
}

/// The "understand" step's answer: the intent (and whether Gemini read it),
/// or a whole search answer from an older server.
class UnderstandAnswer {
  final Map<String, Object?>? intent;
  final bool understood;
  final SearchAnswer? legacy;
  const UnderstandAnswer({this.intent, this.understood = false, this.legacy});
}

/// One answer from `places-search`: the places, best fit first, and the
/// search intent the server used.
class SearchAnswer {
  final List<Restaurant> results;

  /// The server's reading of the craving. The app doesn't interpret it: it
  /// only sends it back as `previousIntent` when the user refines, and the
  /// server validates it again. Null when the server sent none.
  final Map<String, Object?>? intent;

  /// True when open places matched but every one was already shown in this
  /// search session (TASK-005): "no new places", not "nothing open".
  final bool noNewPlaces;

  /// False when nothing open fit the craving and [results] are only the
  /// closest places (TASK-006): the app says so instead of passing them off
  /// as matches.
  final bool matched;

  /// "cheaper" or "closer" when the guest asked for a place cheaper or closer
  /// than the one on screen and none is open (TASK-006); otherwise null.
  final String? nothing;

  /// True when the server compared its places with the card for Cheaper /
  /// Closer (an older server ignores the request and doesn't say this).
  final bool compared;

  /// The server's clock when it answered (UTC), to correct a phone clock
  /// that runs slow; null from an older server.
  final DateTime? serverTime;

  /// True when open matches were found but closed while the server worked:
  /// "out of date, search again", not "nothing open matched".
  final bool closedInFlight;

  const SearchAnswer(this.results,
      {this.intent,
      this.noNewPlaces = false,
      this.matched = true,
      this.nothing,
      this.compared = false,
      this.serverTime,
      this.closedInFlight = false});
}

/// Searches for open restaurants through the `places-search` Edge Function.
///
/// The app never talks to Google directly: the function holds the Places key
/// and returns only places that are open now and inside the radius. Every
/// field shown comes from that response; nothing is filled in here.
class PlacesService {
  PlacesService({
    required this.publishableKey,
    http.Client? client,
    this.timeout = defaultTimeout,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null;

  /// The request carries the user's exact location, so it only ever goes to
  /// Cravera's own project over HTTPS. The address is fixed in code
  /// ([AppConstants.supabaseUrl]), not read from `.env`, and Dart doesn't
  /// follow redirects for POST.
  static final endpoint = Uri.parse('${AppConstants.supabaseUrl}/functions/v1/places-search');

  /// The function that turns a photo name into an image link without the key.
  static final photoEndpoint = Uri.parse('${AppConstants.supabaseUrl}/functions/v1/place-photo');

  /// Only Places photo names are sent, matching what the function accepts.
  static final _photoName = RegExp(r'^places/[A-Za-z0-9_-]{1,300}/photos/[A-Za-z0-9_-]{1,1000}$');

  /// An image link for [photoName], or null if there isn't one. A photo is
  /// optional, so every failure is just "no photo", never an error.
  Future<String?> photoUrl(String photoName) async {
    if (!_photoName.hasMatch(photoName)) return null;
    final request = http.Request('POST', photoEndpoint)
      ..followRedirects = false
      ..headers.addAll({'Content-Type': 'application/json', 'apikey': publishableKey})
      ..body = jsonEncode({'photoName': photoName});
    try {
      final response = await _client.send(request).then(http.Response.fromStream).timeout(timeout);
      if (response.statusCode != 200) return null;
      final uri = (jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>)['photoUri'];
      return uri is String && isSafePhotoUri(uri) ? uri : null;
    } catch (_) {
      return null;
    }
  }

  /// Largest photo we accept; Google's 800 px photos are far smaller.
  static const maxPhotoBytes = 5 * 1024 * 1024;

  /// The photo for [photoName] as image bytes, or null. The app downloads it
  /// itself, without following redirects, so the request can never leave
  /// Google's photo host (Flutter's own image loader would follow them).
  Future<Uint8List?> photoBytes(String photoName) async {
    final link = await photoUrl(photoName);
    if (link == null) return null;
    return _downloadImage(Uri.parse(link), maxPhotoBytes);
  }

  /// Largest avatar we accept; Google's avatars are a few KB.
  static const maxAvatarBytes = 512 * 1024;

  /// A photo author's avatar as image bytes, or null. Only Google's image
  /// host, downloaded the same careful way as the photo. Avatars aren't
  /// Places requests, so they cost nothing.
  Future<Uint8List?> avatarBytes(String avatarUri) async {
    if (!isSafePhotoUri(avatarUri)) return null;
    return _downloadImage(Uri.parse(avatarUri), maxAvatarBytes);
  }

  /// The function that returns one place's details for the smart card.
  static final detailsEndpoint = Uri.parse('${AppConstants.supabaseUrl}/functions/v1/place-details');

  /// Only Places place IDs are sent, matching what the function accepts.
  static final _placeId = RegExp(r'^[A-Za-z0-9_-]{1,300}$');

  /// Details for [placeId] (photos, reviews, summaries, attributes, links),
  /// asked for only when the guest opens the card. Null on any failure: the
  /// card then keeps its search facts and offers Try again.
  ///
  /// [craving] (the guest's words) and [priceLevels] (the search's requested
  /// range) let the server write Cravera's take and check price reasons.
  Future<PlaceDetails?> details(String placeId, {String? craving, List<int> priceLevels = const []}) async {
    if (!_placeId.hasMatch(placeId)) return null;
    final request = http.Request('POST', detailsEndpoint)
      ..followRedirects = false
      ..headers.addAll({'Content-Type': 'application/json', 'apikey': publishableKey})
      ..body = jsonEncode({
        'placeId': placeId,
        // After several refines the whole conversation can pass the limit:
        // send its most recent part, which holds the latest wishes.
        if (craving != null && craving.trim().isNotEmpty) 'craving': recentCraving(craving),
        if (priceLevels.isNotEmpty) 'priceLevels': priceLevels,
      });
    try {
      final response = await _client.send(request).then(http.Response.fromStream).timeout(timeout);
      if (response.statusCode != 200) return null;
      return PlaceDetails.fromJson(jsonDecode(utf8.decode(response.bodyBytes)), placeId);
    } catch (_) {
      return null;
    }
  }

  /// The function behind Google's place suggestions (TASK-009a).
  static final suggestEndpoint = Uri.parse('${AppConstants.supabaseUrl}/functions/v1/place-suggest');

  /// Suggestions answer while the guest is typing, so they don't wait long.
  static const suggestTimeout = Duration(seconds: 6);

  /// A new Autocomplete session token (a version 4 UUID). One token covers the
  /// suggestions for one place being typed and the lookup of the pick. Google
  /// still bills a session's first 12 suggestion requests one by one, so the
  /// sheet asks rarely (a pause in typing, a cap per sheet).
  static String newSessionToken([Random? random]) {
    final r = random ?? Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  /// Google's suggestions for the place being typed, best first (five at
  /// most). Null when they can't be had (offline, rate limited, server
  /// error): the sheet then simply shows none. [near] is the current search
  /// area: only a rough version of it (one decimal place, about 10 km) leaves
  /// the phone, which is all the suggestions need; the server rounds again.
  Future<List<PlaceSuggestion>?> suggestPlaces(String input, {required String sessionToken, SearchLocation? near}) async {
    final words = input.trim();
    if (words.length < 3 || words.length > 120) return null;
    final request = http.Request('POST', suggestEndpoint)
      ..followRedirects = false
      ..headers.addAll({'Content-Type': 'application/json', 'apikey': publishableKey})
      ..body = jsonEncode({
        'input': words,
        'sessionToken': sessionToken,
        if (near != null) 'near': {'latitude': _rough(near.latitude), 'longitude': _rough(near.longitude)},
      });
    try {
      final response = await _client.send(request).then(http.Response.fromStream).timeout(suggestTimeout);
      if (response.statusCode != 200) return null;
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      final list = body is Map ? body['suggestions'] : null;
      if (list is! List) return null;
      final out = <PlaceSuggestion>[];
      for (final s in list) {
        if (s is! Map) continue;
        final id = s['placeId'];
        final title = s['title'];
        final subtitle = s['subtitle'];
        if (id is! String || !_placeId.hasMatch(id) || title is! String || title.trim().isEmpty) continue;
        out.add(PlaceSuggestion(
          placeId: id,
          title: title.trim(),
          subtitle: subtitle is String && subtitle.trim().isNotEmpty ? subtitle.trim() : null,
        ));
        if (out.length == 5) break;
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  static double _rough(double degrees) => (degrees * 10).round() / 10;

  /// Where a picked suggestion is: coordinates and Google's address for it.
  /// Null on any failure. Sending the session's token ends the session.
  Future<({double latitude, double longitude, String? address})?> resolveSuggestion(
    String placeId, {
    required String sessionToken,
  }) async {
    if (!_placeId.hasMatch(placeId)) return null;
    final request = http.Request('POST', suggestEndpoint)
      ..followRedirects = false
      ..headers.addAll({'Content-Type': 'application/json', 'apikey': publishableKey})
      ..body = jsonEncode({'mode': 'resolve', 'placeId': placeId, 'sessionToken': sessionToken});
    try {
      final response = await _client.send(request).then(http.Response.fromStream).timeout(suggestTimeout);
      if (response.statusCode != 200) return null;
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is! Map) return null;
      final lat = body['latitude'];
      final lng = body['longitude'];
      if (lat is! num || lng is! num || !lat.isFinite || !lng.isFinite || lat.abs() > 90 || lng.abs() > 180) return null;
      final address = body['address'];
      return (
        latitude: lat.toDouble(),
        longitude: lng.toDouble(),
        address: address is String && address.trim().isNotEmpty ? address.trim() : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// The function that returns fresh basics for saved places (TASK-004).
  static final savedEndpoint = Uri.parse('${AppConstants.supabaseUrl}/functions/v1/saved-places');

  /// Fresh name, address, city and location for the signed-in person's own
  /// saved places (the newest 50). No place IDs are sent: the function reads
  /// the person's rows with [accessToken], so RLS decides. Null when the whole
  /// request fails; a place Google can't answer for comes back failed.
  /// Google's hours now for up to 3 of the person's own saved places
  /// ("Open now from your list", TASK-011 PR 3); null if they can't be read.
  /// The server checks every ID is one of theirs.
  Future<List<SavedHours>?> savedHours({required String accessToken, required List<String> placeIds}) async {
    final request = http.Request('POST', savedEndpoint)
      ..followRedirects = false
      ..headers.addAll({
        'Content-Type': 'application/json',
        'apikey': publishableKey,
        'Authorization': 'Bearer $accessToken',
      })
      ..body = jsonEncode({'hours': placeIds});
    try {
      final response = await _client.send(request).then(http.Response.fromStream).timeout(timeout);
      if (response.statusCode != 200) return null;
      final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final hours = json['hours'];
      if (hours is! List) return null;
      final serverTime = json['serverTime'] is String ? DateTime.tryParse(json['serverTime'] as String) : null;
      return [
        for (final h in hours)
          // A place whose lookup failed is left out, so it waits before being asked again.
          if (h is Map<String, dynamic> && h['placeId'] is String && placeIds.contains(h['placeId']) && h['error'] == null)
            SavedHours.fromJson(h, serverTime: serverTime),
      ];
    } catch (_) {
      return null;
    }
  }

  Future<List<SavedBasics>?> savedBasics({required String accessToken}) async {
    final request = http.Request('POST', savedEndpoint)
      ..followRedirects = false
      ..headers.addAll({
        'Content-Type': 'application/json',
        'apikey': publishableKey,
        'Authorization': 'Bearer $accessToken',
      })
      ..body = '{}';
    try {
      final response = await _client.send(request).then(http.Response.fromStream).timeout(timeout);
      if (response.statusCode != 200) return null;
      final places = (jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>)['places'];
      if (places is! List) return null;
      final out = <SavedBasics>[];
      for (final p in places) {
        if (p is! Map<String, dynamic>) continue;
        final id = p['placeId'];
        if (id is! String || !_placeId.hasMatch(id)) continue;
        final name = p['name'];
        final lat = p['latitude'];
        final lng = p['longitude'];
        out.add(SavedBasics(
          placeId: id,
          name: name is String && name.trim().isNotEmpty ? name.trim() : null,
          address: p['address'] is String ? p['address'] as String : null,
          city: p['city'] is String ? p['city'] as String : null,
          latitude: lat is num && lng is num ? lat.toDouble() : null,
          longitude: lat is num && lng is num ? lng.toDouble() : null,
          cuisine: p['cuisine'] is String && (p['cuisine'] as String).trim().isNotEmpty ? (p['cuisine'] as String).trim() : null,
          photo: DetailPhoto.fromJson(p['photo']),
          missing: p['error'] == 'not_found',
        ));
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  /// Downloads an image from [link] without following redirects, reading at
  /// most [maxBytes]. Any failure is null.
  Future<Uint8List?> _downloadImage(Uri link, int maxBytes) async {
    final request = http.Request('GET', link)..followRedirects = false;
    StreamSubscription<List<int>>? reading;
    try {
      final response = await _client.send(request).timeout(timeout);
      // Decide from the headers before reading any of the body.
      final type = response.headers['content-type'] ?? '';
      final declared = response.contentLength;
      if (response.statusCode != 200 || !type.startsWith('image/') || (declared != null && declared > maxBytes)) {
        unawaited(response.stream.listen(null).cancel());
        return null;
      }
      // Read chunk by chunk and stop as soon as the limit is passed, so a
      // large or endless answer never fills memory.
      final bytes = BytesBuilder(copy: false);
      final done = Completer<Uint8List?>();
      reading = response.stream.listen(
        (chunk) {
          bytes.add(chunk);
          if (bytes.length > maxBytes && !done.isCompleted) done.complete(null);
        },
        onError: (Object _) {
          if (!done.isCompleted) done.complete(null);
        },
        onDone: () {
          if (!done.isCompleted) done.complete(bytes.isEmpty ? null : bytes.takeBytes());
        },
        cancelOnError: true,
      );
      return await done.future.timeout(timeout, onTimeout: () => null);
    } catch (_) {
      return null;
    } finally {
      await reading?.cancel(); // stops a download that passed the limit or timed out
    }
  }

  /// Images load only from Google's photo host over HTTPS.
  static bool isSafePhotoUri(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme == 'https' &&
        (uri.host == 'googleusercontent.com' || uri.host.endsWith('.googleusercontent.com'));
  }

  /// Reads `SUPABASE_PUBLISHABLE_KEY` from `.env`. Returns null when it is
  /// missing, so callers can show [PlacesSearchError.notConfigured].
  static PlacesService? fromEnv({http.Client? client}) {
    String? key;
    try {
      key = dotenv.maybeGet('SUPABASE_PUBLISHABLE_KEY');
    } catch (_) {
      return null; // `.env` was never loaded.
    }
    if (key == null || key.trim().isEmpty) return null;
    return PlacesService(publishableKey: key.trim(), client: client);
  }

  final String publishableKey;
  final http.Client _client;
  final bool _ownsClient;

  /// Closes the HTTP client this service created. A client passed in stays
  /// open: whoever created it closes it.
  void close() {
    if (_ownsClient) _client.close();
  }

  /// Longer than the function's own 11 s budget for the whole search
  /// (Gemini, Places, Gemini), so the app never gives up on an answer that is
  /// still on its way.
  static const defaultTimeout = Duration(seconds: 15);
  final Duration timeout;

  /// How long the "understand" step may take before the app searches without
  /// it. The whole search (understand, then search) keeps to one wait.
  static const understandTimeout = Duration(seconds: 5);

  /// Asks the server only to read the craving (TASK-UI-4), so the app can
  /// show what Cravera understood while it searches. Returns the server's
  /// intent and whether Gemini read it (false: the guest's own words); a whole
  /// search answer if an older server ran the search instead (use it, don't
  /// search twice); or null on any failure: the search then runs without it.
  Future<UnderstandAnswer?> understand({
    required String query,
    required SearchLocation near,
    Map<String, Object?>? previousIntent,
    int? localHour,
    int? radiusMeters,
    List<String>? excludePlaceIds,
  }) async {
    // The same fields a search sends, so that if an older server runs a whole
    // search on this call, its answer is the right one to show.
    final request = http.Request('POST', endpoint)
      ..followRedirects = false
      ..headers.addAll({'Content-Type': 'application/json', 'apikey': publishableKey})
      ..body = jsonEncode({
        'mode': 'understand',
        'query': query,
        'latitude': near.latitude,
        'longitude': near.longitude,
        'radiusMeters': ?radiusMeters,
        'previousIntent': ?previousIntent,
        'localHour': ?localHour,
        'excludePlaceIds': ?excludePlaceIds,
      });
    try {
      final response = await _client.send(request).then(http.Response.fromStream).timeout(understandTimeout);
      if (response.statusCode != 200) return null;
      final body = utf8.decode(response.bodyBytes);
      final intent = parseIntent(body);
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['mode'] == 'understand') {
        return intent == null ? null : UnderstandAnswer(intent: intent, understood: decoded['understood'] == true);
      }
      // An older server ignores `mode` and searches: that answer is the result.
      if (decoded['results'] is List) {
        return UnderstandAnswer(
          legacy: SearchAnswer(
            parseResults(body),
            intent: intent,
            noNewPlaces: parseNoNewPlaces(body),
            matched: parseMatched(body),
          ),
        );
      }
      return null;
    } on Exception {
      return null;
    }
  }

  /// Returns open restaurants for [query] around [near], best match first.
  /// Empty results mean nothing matched. When refining, [previousIntent] is
  /// the intent of the search being refined. [localHour] (0-23) lets the
  /// server read "late-night" or "breakfast". Throws [PlacesSearchException].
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
    // Never follow a redirect: it could replay the location to another server.
    // A 3xx answer is treated as a server failure below. (Browsers ignore
    // this setting; web is not a v0.1.0 target.)
    final request = http.Request('POST', endpoint)
      ..followRedirects = false
      ..headers.addAll({'Content-Type': 'application/json', 'apikey': publishableKey})
      ..body = jsonEncode({
        'query': query,
        'latitude': near.latitude,
        'longitude': near.longitude,
        'radiusMeters': ?radiusMeters,
        'previousIntent': ?previousIntent,
        'localHour': ?localHour,
        'excludePlaceIds': ?excludePlaceIds,
        // The intent from [understand], so the server doesn't ask Gemini twice.
        'intent': ?intent,
        // False (a fallback) tells the server not to call Gemini again.
        if (intent != null) 'intentUnderstood': intentUnderstood,
        // What is left of the app's wait, so the server answers within it.
        'budgetMs': ?timeLeft?.inMilliseconds,
        // This app shows "these are the closest matches" (TASK-006).
        'closestOk': true,
        // Cheaper / Closer than the place on screen (TASK-006).
        'than': ?than,
      });
    final http.Response response;
    try {
      response = await _client.send(request).then(http.Response.fromStream).timeout(timeLeft ?? timeout);
    } on TimeoutException {
      throw const PlacesSearchException(PlacesSearchError.network);
    } on http.ClientException {
      throw const PlacesSearchException(PlacesSearchError.network);
    }

    switch (response.statusCode) {
      case 200:
        final String body;
        try {
          body = utf8.decode(response.bodyBytes);
        } on FormatException {
          throw const PlacesSearchException(PlacesSearchError.server);
        }
        return SearchAnswer(
          parseResults(body),
          intent: parseIntent(body),
          noNewPlaces: parseNoNewPlaces(body),
          matched: parseMatched(body),
          nothing: parseNothing(body),
          compared: parseCompared(body),
          serverTime: parseServerTime(body),
          closedInFlight: parseFlag(body, 'closedInFlight'),
        );
      case 400:
        throw const PlacesSearchException(PlacesSearchError.rejected);
      case 401:
      case 403:
        throw const PlacesSearchException(PlacesSearchError.notConfigured);
      case 429:
        // The server's rate limits: nothing was searched. Which limit decides
        // what to tell the guest ("a few minutes" or "tomorrow").
        throw PlacesSearchException(_isDailyLimit(response) ? PlacesSearchError.dailyLimit : PlacesSearchError.tooMany);
      default:
        throw const PlacesSearchException(PlacesSearchError.server);
    }
  }

  static bool _isDailyLimit(http.Response response) {
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      return body is Map && body['limit'] == 'daily';
    } on FormatException {
      return false;
    }
  }

  /// Parses the function's `{"results": [...]}` body. Entries without an ID,
  /// name or location are skipped rather than shown half-empty.
  static List<Restaurant> parseResults(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw const PlacesSearchException(PlacesSearchError.server);
    }
    final results = decoded is Map<String, dynamic> ? decoded['results'] : null;
    if (results is! List) throw const PlacesSearchException(PlacesSearchError.server);

    final restaurants = <Restaurant>[];
    for (final item in results) {
      if (item is! Map<String, dynamic>) continue;
      final placeId = _string(item['placeId']);
      final name = _string(item['name']);
      final latitude = _double(item['latitude']);
      final longitude = _double(item['longitude']);
      if (placeId == null || name == null || latitude == null || longitude == null) continue;
      if (latitude.abs() > 90 || longitude.abs() > 180) continue;
      restaurants.add(Restaurant(
        placeId: placeId,
        name: name,
        address: _string(item['address']),
        cuisine: _string(item['cuisine']),
        priceLevel: _int(item['priceLevel']),
        rating: _double(item['rating']),
        distanceMeters: _int(item['distanceMeters']),
        photoName: _string(item['photoName']),
        photoAuthor: _string(item['photoAuthor']),
        photoAuthorUri: _httpsUrl(item['photoAuthorUri']),
        photoAuthors: _authors(item),
        photoMapsUri: _mapsUrl(item['photoMapsUri']),
        latitude: latitude,
        longitude: longitude,
        reasons: _reasons(item['reasons']),
        closesAt: _time(item['closesAt']),
        hoursToday: _shortText(item['hoursToday']),
        hoursDate: _pattern(item['hoursDate'], _dateOnly),
        dayEndsAt: _time(item['dayEndsAt']),
        closesLocal: _pattern(item['closesLocal'], _wallTime),
      ));
    }
    // Rows that all fail mean the response changed shape: that is a server
    // problem, not "nothing matched".
    if (results.isNotEmpty && restaurants.isEmpty) throw const PlacesSearchException(PlacesSearchError.server);
    return restaurants;
  }

  /// The `intent` object of a response body, or null.
  /// False only when the server says nothing fit and these are the closest
  /// places (TASK-006); an older server never says so.
  static bool parseMatched(String body) {
    try {
      final decoded = jsonDecode(body);
      return !(decoded is Map<String, dynamic> && decoded['matched'] == false);
    } on FormatException {
      return true;
    }
  }

  /// True only when the answer's [key] is exactly `true`.
  static bool parseFlag(String body, String key) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> && decoded[key] == true;
    } on FormatException {
      return false;
    }
  }

  /// The server's clock in its answer, or null.
  static DateTime? parseServerTime(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? _time(decoded['serverTime']) : null;
    } on FormatException {
      return null;
    }
  }

  /// True when the server says it compared its places with the card.
  static bool parseCompared(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> && decoded['compared'] == true;
    } on FormatException {
      return false;
    }
  }

  /// "cheaper" or "closer" when the server says nothing cheaper or closer is open.
  static String? parseNothing(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      final nothing = decoded['nothing'];
      return nothing == 'cheaper' || nothing == 'closer' ? nothing as String : null;
    } on FormatException {
      return null;
    }
  }

  /// True only when the server says every open match was already shown.
  static bool parseNoNewPlaces(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> && decoded['noNewPlaces'] == true;
    } on FormatException {
      return false;
    }
  }

  static Map<String, Object?>? parseIntent(String body) {
    try {
      final decoded = jsonDecode(body);
      final intent = decoded is Map<String, dynamic> ? decoded['intent'] : null;
      return intent is Map<String, dynamic> ? Map.unmodifiable(intent) : null;
    } on FormatException {
      return null;
    }
  }

  /// The server's reasons for this pick. Only short plain strings are kept;
  /// anything else is dropped.
  static List<String> _reasons(Object? v) => v is List
      ? List.unmodifiable(v.whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty && s.length <= 30).take(4))
      : const [];

  /// The photo's authors (older servers send only `photoAuthor`; see
  /// [Restaurant.photoCredits]). Avatars load only from Google's image host.
  static List<PhotoAuthor> _authors(Map<String, dynamic> item) {
    final list = item['photoAuthors'];
    final authors = <PhotoAuthor>[];
    if (list is List) {
      for (final a in list) {
        if (a is! Map<String, dynamic>) continue;
        final name = _string(a['name'])?.trim();
        if (name == null) continue;
        final avatar = _httpsUrl(a['avatarUri']);
        authors.add(PhotoAuthor(
          name: name,
          uri: _httpsUrl(a['uri']),
          avatarUri: avatar != null && isSafePhotoUri(avatar) ? avatar : null,
        ));
      }
    }
    return List.unmodifiable(authors);
  }

  /// A Google Maps link (https, google.com or maps.app.goo.gl), or null.
  static String? _mapsUrl(Object? v) {
    final s = _httpsUrl(v);
    final host = s == null ? '' : Uri.parse(s).host;
    final ok = host == 'google.com' || host.endsWith('.google.com') || host == 'maps.app.goo.gl';
    return ok ? s : null;
  }

  static String? _httpsUrl(Object? v) {
    final s = _string(v);
    final uri = s == null ? null : Uri.tryParse(s);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty ? s : null;
  }

  /// A UTC timestamp (ISO 8601), or null.
  static DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v)?.toUtc() : null;

  static final _dateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  static final _wallTime = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$');

  /// [v] when it is a string matching [format] exactly, else null.
  static String? _pattern(Object? v, RegExp format) => v is String && format.hasMatch(v) ? v : null;

  /// A short single line of display text (at most 60 characters), or null.
  static String? _shortText(Object? v) {
    final s = _string(v)?.trim();
    return s != null && s.length <= 60 && !s.contains('\n') ? s : null;
  }

  static String? _string(Object? v) => v is String && v.trim().isNotEmpty ? v : null;
  static double? _double(Object? v) => v is num && v.isFinite ? v.toDouble() : null;
  static int? _int(Object? v) => v is num && v.isFinite ? v.round() : null;
}

/// The craving as sent with a details request: whole when it fits the
/// server's limit, else its last [CravingLimits.maxQuery] characters, starting
/// at a word.
String recentCraving(String craving) {
  final c = craving.trim();
  if (c.length <= CravingLimits.maxQuery) return c;
  final tail = c.substring(c.length - CravingLimits.maxQuery);
  final space = tail.indexOf(' ');
  return (space > 0 && space < tail.length - 1 ? tail.substring(space + 1) : tail).trim();
}

/// Shared limits for what the app sends.
abstract final class CravingLimits {
  /// The server refuses longer cravings.
  static const maxQuery = 200;
}
