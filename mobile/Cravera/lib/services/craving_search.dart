import 'package:flutter/foundation.dart';

import '../core/opening_hours.dart' show closesSoonWithin;
import '../models/place_details.dart';
import '../models/restaurant.dart';
import 'location_service.dart';
import 'place_viewer.dart' show PlacePageMedia;
import 'places_service.dart';

/// Where a craving search is: nothing yet, asking the server, showing one
/// place, listing the closest places because none fit ([closest]), out of
/// places, failed, or too old to trust (places may have closed).
enum SearchStatus { idle, loading, showing, closest, exhausted, failed, expired }

/// One craving search and the user's way through its results.
///
/// A search asks the server once. "No" moves to the next result from the
/// same answer without a new request. When the results run out the status is
/// [SearchStatus.exhausted] and the screen asks the user to refine, which
/// runs a new search that changes the previous one (the server gets the added
/// text and the previous search's intent).
class CravingSearch extends ChangeNotifier implements PlacePageMedia {
  CravingSearch({this.places, DateTime Function()? clock, Duration Function()? elapsed})
      : _now = clock ?? DateTime.now,
        _elapsed = elapsed ?? _stopwatch();

  static Duration Function() _stopwatch() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// The server refuses longer cravings, so they are stopped before sending.
  static const maxQueryLength = 200;

  /// "Open now" was true when we searched. After this long, places may have
  /// closed, so the results are dropped and the user searches again.
  static const freshFor = Duration(minutes: 15);

  final DateTime Function() _now;

  /// Time that only moves forward (a stopwatch), whatever the phone's
  /// clock does. Tests pass their own.
  final Duration Function() _elapsed;

  /// The time to judge opening hours and freshness by: the server's clock
  /// from its last answer, plus the time since that request left, which is
  /// the latest the true time can be, so a pick expires early, never late.
  /// "Time since" is the larger of the stopwatch (immune to the phone's clock
  /// being set back) and the phone's clock (which keeps counting in deep
  /// sleep, when Android's stopwatch stops). The phone's clock alone only
  /// without a server time (an older server).
  DateTime get now {
    final server = _serverTime;
    if (server == null) return _now();
    final watched = _elapsed() - _sentAt;
    final walled = _now().difference(_sentPhone);
    return server.add(watched > walled ? watched : walled);
  }

  /// The earliest the true time can be: the server's clock plus the
  /// stopwatch since the answer arrived (the server stamped it before
  /// that), and nothing from the phone's clock (which may have been moved
  /// forward). Used where being early would mislead, like "Closes soon";
  /// [now] decides expiry.
  DateTime get earliestNow {
    final server = _serverTime;
    return server == null ? _now() : server.add(_elapsed() - _receivedAt);
  }

  DateTime? _serverTime;
  Duration _sentAt = Duration.zero;
  Duration _receivedAt = Duration.zero;
  DateTime _sentPhone = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  DateTime? _searchedAt;

  /// Null when the app has no publishable key: every search then fails with
  /// [PlacesSearchError.notConfigured].
  final PlacesService? places;

  SearchStatus _status = SearchStatus.idle;
  String _query = '';

  /// What the guest typed, one entry per message: the craving, then each
  /// refine. The chat shows each as its own bubble.
  List<String> _messages = const [];
  SearchLocation? _near;

  /// What was actually sent, so [retry] repeats it exactly. When refining,
  /// [_sentQuery] is only the added text and [_sentIntent] the previous intent.
  String _sentQuery = '';
  Map<String, Object?>? _sentIntent;

  /// The intent of the current answer, sent back when the user refines.
  Map<String, Object?>? _intent;
  List<Restaurant> _results = const [];
  int _index = 0;
  int _rejections = 0;

  /// Place IDs shown in this search session (the first craving and every
  /// refine of it), oldest first. A refine sends them so the server leaves
  /// them out, and they are filtered here too: a place the guest already saw
  /// (and said No to) never comes back in the same session (TASK-005).
  final List<String> _shown = [];

  /// Places the guest said No to in this session. Even a retry (after an
  /// error, or to refresh expired results) never brings these back.
  final List<String> _rejected = [];

  /// The most IDs sent with one request (the server accepts this many).
  static const maxExcluded = 100;

  void _markShown() {
    if (_status != SearchStatus.showing) return;
    final id = _results[_index].placeId;
    if (!_shown.contains(id)) _shown.add(id);
  }
  PlacesSearchError? _error;

  /// Numbers each search. Only the newest may write its result, so a slow
  /// answer can't replace a newer search or reappear after a reset.
  int _request = 0;

  SearchStatus get status => _status;

  /// Changes with every search (including refines and retries), so a screen
  /// can remember something for one search only.
  int get searchId => _request;
  String get query => _query;

  /// Where the current search and its refines looked, so the card says how
  /// far a place is from there.
  SearchLocation? get near => _near;

  /// The guest's messages in this search, oldest first.
  List<String> get messages => _messages;
  PlacesSearchError? get error => _error;

  /// How many places the user has said No to in this search.
  int get rejections => _rejections;

  /// After this many Nos, the screen offers a small "Narrow it down" option.
  /// Earlier felt pushy (maintainer, 2026-11-26).
  static const offerRefineAfter = 5;

  /// Whether to offer narrowing the search, under the current card.
  bool get offerRefine => _status == SearchStatus.showing && _rejections >= offerRefineAfter;

  /// Photo bytes by place ID, fetched only for places actually shown. A key
  /// with a null value means "asked, no photo (yet)".
  final Map<String, Uint8List?> _photos = {};

  /// Avatar bytes by avatar link, for the authors of photos that loaded.
  final Map<String, Uint8List?> _avatars = {};

  /// The avatar at [avatarUri], once it has loaded; null shows an initial.
  @override
  Uint8List? avatar(String? avatarUri) => avatarUri == null ? null : _avatars[avatarUri];

  /// The place to show, while [status] is [SearchStatus.showing].
  Restaurant? get current => _status == SearchStatus.showing ? _results[_index] : null;

  /// The photo of [current], once it has loaded; null means show the placeholder.
  Uint8List? get currentPhoto {
    final place = current;
    return place == null ? null : _photos[place.placeId];
  }

  /// Fetches the photo for the first pick of a search only (maintainer,
  /// 2026-11-27: keep photos free), so No never makes a Google request.
  /// A late answer from an
  /// older search is dropped.
  void _loadPhoto() {
    final service = places;
    if (_status != SearchStatus.showing || service == null) return;
    final place = _results[_index];
    final name = place.photoName;
    if (name == null || _photos.containsKey(place.placeId)) return;
    _photos[place.placeId] = null;
    final request = _request;
    service.photoBytes(name).then((bytes) {
      if (request != _request) return;
      if (bytes == null) {
        // The gallery shares this download: its first page offers Try again.
        _galleryFailed.add(name);
        notifyListeners();
        return;
      }
      _photos[place.placeId] = bytes;
      notifyListeners();
      _loadAvatars(place, service, request);
    });
  }

  /// Fetches the avatars of the photo's authors, once the photo is shown
  /// (their credit only appears with it).
  void _loadAvatars(Restaurant place, PlacesService service, int request) =>
      _loadAvatarsOf(place.photoAuthors, service, request);

  /// Loads the avatars of [authors] (for example reviewers) for the current
  /// search; each loads once. Never notifies synchronously.
  @override
  void loadAvatars(List<PhotoAuthor> authors) {
    final service = places;
    if (service != null) _loadAvatarsOf(authors, service, _request);
  }

  void _loadAvatarsOf(List<PhotoAuthor> authors, PlacesService service, int request) {
    for (final author in authors) {
      final link = author.avatarUri;
      if (link == null || _avatars.containsKey(link)) continue;
      _avatars[link] = null;
      service.avatarBytes(link).then((bytes) {
        if (request != _request || bytes == null) return;
        _avatars[link] = bytes;
        notifyListeners();
      });
    }
  }

  /// Details by place ID (TASK-UI-4). Each place loads its own as it is
  /// shown (the first pick, then each place after No), never during the
  /// search request and never for places the guest hasn't reached.
  final Map<String, DetailsLoad> _details = {};

  /// The details of [current], or null if the guest hasn't opened it.
  DetailsLoad? get currentDetails {
    final place = current;
    return place == null ? null : _details[place.placeId];
  }

  /// Loads [current]'s details: one automatic attempt per shown place; only
  /// Try again after a failure sends another; calls while one is on its way
  /// share it. A late answer from an older search is dropped.
  void openDetails() {
    final service = places;
    final place = current;
    if (place == null || service == null) return;
    final id = place.placeId;
    final existing = _details[id];
    if (existing != null && existing.status != DetailsStatus.failed) return;
    _details[id] = const DetailsLoad(DetailsStatus.loading);
    notifyListeners();
    final request = _request;
    final levels = _intent?['priceLevels'];
    service.details(
      id,
      craving: _query,
      priceLevels: [if (levels is List) for (final l in levels) if (l is int) l],
    ).then((details) {
      if (request != _request) return;
      _details[id] = details == null ? const DetailsLoad(DetailsStatus.failed) : DetailsLoad(DetailsStatus.loaded, details);
      notifyListeners();
    });
  }

  /// Gallery photo bytes by photo name (TASK-UI-4), for the opened card.
  /// A key with a null value means "asked, nothing (yet)".
  final Map<String, Uint8List?> _gallery = {};

  /// The gallery photo [name], once loaded. The first gallery photo is
  /// usually the search photo, which is reused rather than fetched again.
  @override
  Uint8List? galleryPhoto(String name) {
    final place = current;
    if (place != null && place.photoName == name && _photos[place.placeId] != null) return _photos[place.placeId];
    return _gallery[name];
  }

  /// Fetches one gallery photo, when the guest swipes to it (never ahead),
  /// and its authors' avatars. Never notifies synchronously, so a screen
  /// may call it while building. A late answer from an older search is dropped.
  ///
  /// A failed photo is not asked for again on rebuilds, only when the guest
  /// taps Try again ([retry]).
  @override
  void loadGalleryPhoto(DetailPhoto photo, {bool retry = false}) {
    final service = places;
    if (service == null || current == null) return;
    if (galleryPhoto(photo.name) != null) {
      _loadAvatarsOf(photo.authors, service, _request);
      return;
    }
    // The search photo's own download is still on its way: share it rather
    // than starting a second one that could finish differently.
    final place = current!;
    if (place.photoName == photo.name && _photos.containsKey(place.placeId) && !_galleryFailed.contains(photo.name)) {
      return;
    }
    if (_galleryFailed.contains(photo.name)) {
      if (!retry) return;
      _galleryFailed.remove(photo.name);
      notifyListeners();
    }
    if (_gallery.containsKey(photo.name)) return; // already on its way
    _gallery[photo.name] = null;
    final request = _request;
    service.photoBytes(photo.name).then((bytes) {
      if (request != _request) return;
      if (bytes == null) {
        _gallery.remove(photo.name);
        _galleryFailed.add(photo.name);
        notifyListeners();
        return;
      }
      _gallery[photo.name] = bytes;
      notifyListeners();
      _loadAvatarsOf(photo.authors, service, request);
    });
  }

  /// Gallery photos whose download failed in this search.
  final Set<String> _galleryFailed = {};

  /// True when the gallery photo [name] failed to load (show Try again).
  @override
  bool galleryFailed(String name) => _galleryFailed.contains(name) && galleryPhoto(name) == null;

  /// The opened card's gallery: the search photo first whenever the pick
  /// has one (so opening the card never loses a photo that already shows),
  /// then the other details photos, at most [maxGallery] in all. The order depends only on the names, never on what has
  /// loaded, so pages don't move while the guest swipes.
  /// The most photos the gallery shows (TASK-UI-4).
  static const maxGallery = 5;

  @override
  List<DetailPhoto> get pageGallery => currentGallery;

  List<DetailPhoto> get currentGallery {
    final place = current;
    final photos = currentDetails?.details?.photos ?? const <DetailPhoto>[];
    if (place == null || photos.isEmpty) return const [];
    final name = place.photoName;
    if (name == null) return photos;
    final same = photos.where((p) => p.name == name);
    final first = same.isNotEmpty
        ? same.first
        : DetailPhoto(name: name, authors: place.photoCredits, mapsUri: place.photoMapsUri);
    // Google names the same picture differently in search and in details, and
    // sends photos in the same order: a first details photo by the same
    // authors as the search photo is that picture, so it isn't shown twice.
    final rest = [
      for (final (i, p) in photos.indexed)
        if (p.name != name && !(i == 0 && same.isEmpty && _sameAuthors(p.authors, place.photoCredits))) p,
    ];
    return [first, ...rest].take(maxGallery).toList();
  }

  static bool _sameAuthors(List<PhotoAuthor> a, List<PhotoAuthor> b) =>
      a.isNotEmpty && a.length == b.length && [for (var i = 0; i < a.length; i++) a[i].name == b[i].name].every((x) => x);

  /// The gallery photo [name] arrived but can't be shown (not a readable
  /// image): forget its bytes and offer Try again, like a failed download.
  @override
  void galleryPhotoBroken(String name) {
    if (_galleryFailed.contains(name)) return;
    _gallery.remove(name);
    final place = current;
    if (place != null && place.photoName == name) _photos[place.placeId] = null;
    _galleryFailed.add(name);
    notifyListeners();
  }

  /// True when the craving is longer than the server accepts.
  bool get queryTooLong => _sentQuery.length > maxQueryLength;

  /// True when the server found nothing at all (rather than the user
  /// rejecting every result).
  bool get foundNothing => _status == SearchStatus.exhausted && _results.isEmpty;

  /// True when the last answer had open matches, but the guest had already
  /// seen all of them in this session (TASK-005).
  bool get noNewPlaces => foundNothing && _noNewPlaces;
  bool _noNewPlaces = false;

  /// "cheaper" or "closer" when the guest asked for a place cheaper or closer
  /// than the one shown and none is open (TASK-006).
  String? get nothingRelative => foundNothing ? _nothingRelative : null;
  String? _nothingRelative;

  /// "cheaper" or "closer" when the places an older server sent didn't beat
  /// the one shown: no claim about what is open, only that none was found.
  String? get relativeMiss => foundNothing ? _relativeMiss : null;

  /// "cheaper" or "closer" when the places shown answer Cheaper / Closer.
  String? get comparedTo {
    final than = _sentThan;
    if (than == null) return null;
    return than['priceLevel'] != null ? 'cheaper' : 'closer';
  }
  String? _relativeMiss;

  /// True while the places shown are only the closest ones, because nothing
  /// open fit the craving (TASK-006).
  bool get closestOnly => _status == SearchStatus.showing && _closestOnly;
  bool _closestOnly = false;

  /// The most places the chat lists when nothing fit the craving.
  static const maxClosestListed = 3;

  /// While [status] is [SearchStatus.closest]: the first open places of an
  /// answer in which nothing fit the craving, for the chat to list. Nothing
  /// is loaded for them (no details, no photo) until the guest opens one
  /// with [openClosest]. A place whose closing time has passed is left out.
  List<Restaurant> get closestPlaces => _status != SearchStatus.closest
      ? const []
      : [for (final r in _results) if (!_hasClosed(r)) r].take(maxClosestListed).toList();

  /// The chat calls this when a row of [closestPlaces] has become visible.
  /// A place the guest was shown in the list counts as seen, like a pick: a
  /// refine leaves it out, so the same list can't come straight back
  /// (TASK-005). Only rows actually revealed count: a place of the answer
  /// that was never on screen stays eligible. Never notifies.
  void closestRowShown(String placeId) {
    if (_status != SearchStatus.closest || _shown.contains(placeId)) return;
    if (_results.any((r) => r.placeId == placeId)) _shown.add(placeId);
  }

  /// Opens a place from [closestPlaces] as the pick: no request, the places
  /// already answered. The others follow it in the server's order, so "No"
  /// walks on through them. Its details (and the search's one photo) load
  /// now, as they do for any pick.
  void openClosest(String placeId) {
    if (_status != SearchStatus.closest || !checkFresh()) return;
    final at = _results.indexWhere((r) => r.placeId == placeId);
    if (at < 0 || _hasClosed(_results[at])) {
      notifyListeners(); // the list drops a place that has closed
      return;
    }
    _results = List.unmodifiable([_results[at], for (final (i, r) in _results.indexed) if (i != at) r]);
    _index = 0;
    _status = SearchStatus.showing;
    _markShown();
    notifyListeners();
    _loadPhoto();
    openDetails();
  }

  /// Searches for [query] around [near]. Empty queries are ignored.
  Future<void> start(String query, SearchLocation near) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    _messages = List.unmodifiable([trimmed]);
    _shown.clear(); // a new craving starts a new session
    _rejected.clear();
    await _run(display: trimmed, send: trimmed, previous: null, near: near);
  }

  /// The signed-in person's default search distance (from their profile), or
  /// null for the server's default. Read when each search or refine is sent.
  int? radiusMeters;

  /// The place IDs the last request left out, so [retry] repeats it exactly
  /// (an expired search shows its places again; a refine still skips them).
  List<String> _sentExcluded = const [];

  /// The `than` of the last request (Cheaper / Closer), sent again on retry.
  Map<String, Object?>? _sentThan;

  /// Every place shown so far in this session. The request sends only the
  /// newest [maxExcluded]; the answer is filtered against all of them.
  List<String> get _excludeNow => List.unmodifiable(_shown);

  Future<void> _run({
    required String display,
    required String send,
    required Map<String, Object?>? previous,
    required SearchLocation near,
    List<String> exclude = const [],
    Map<String, Object?>? than,
  }) async {
    final request = ++_request;
    _sentExcluded = exclude;
    _sentThan = than;
    _nothingRelative = null;
    _relativeMiss = null;
    _query = display;
    _sentQuery = send;
    _sentIntent = previous;
    _intent = null;
    _near = near;
    _results = const [];
    _index = 0;
    _rejections = 0;
    _error = null;
    _searchedAt = null;
    _photos.clear(); // photo links are short-lived; each search starts fresh
    _avatars.clear();
    _details.clear();
    _gallery.clear();
    _galleryFailed.clear();
    if (send.length > maxQueryLength) {
      // Retrying can't help: the user has to shorten it.
      _fail(PlacesSearchError.rejected);
      return;
    }
    _status = SearchStatus.loading;
    _understood = null;
    _understanding = true;
    notifyListeners();

    final service = places;
    if (service == null) {
      _fail(PlacesSearchError.notConfigured);
      return;
    }
    // 1. What Cravera understood, shown while it searches (TASK-UI-4). Any
    //    failure: search without it, as before. Both steps keep to one wait.
    final waited = Stopwatch()..start();
    final excludeSent = exclude.isEmpty
        ? null
        : (exclude.length > maxExcluded ? exclude.sublist(exclude.length - maxExcluded) : exclude);
    final read = await service.understand(
      query: send,
      near: near,
      previousIntent: previous,
      localHour: _now().hour,
      radiusMeters: radiusMeters,
      excludePlaceIds: excludeSent,
    );
    if (request != _request) return;
    _understanding = false;
    final intentRead = read?.intent;
    _understood = intentRead != null && read!.understood ? understoodLabels(intentRead) : const [];
    notifyListeners();
    final left = service.timeout - waited.elapsed;
    try {
      // An older server already searched in the understand call: use that.
      final sentAt = _elapsed();
      final sentPhone = _now();
      final answer = read?.legacy ?? await service.search(
        intent: intentRead,
        intentUnderstood: read?.understood ?? false,
        timeLeft: left < const Duration(seconds: 1) ? const Duration(seconds: 1) : left,
        query: send,
        near: near,
        radiusMeters: radiusMeters,
        previousIntent: previous,
        localHour: _now().hour,
        excludePlaceIds: exclude.isEmpty
            ? null
            : (exclude.length > maxExcluded ? exclude.sublist(exclude.length - maxExcluded) : exclude),
        than: than,
      );
      if (request != _request) return; // a newer search or a reset won
      // Also here, not only on the server: never show a place twice.
      // Cheaper / Closer are checked here too: an older server ignores `than`.
      // Hours only with the server's clock to judge them by: without it (an
      // older server) the card claims nothing about closing, as before hours.
      final timed = answer.serverTime != null;
      // Our own server over HTTPS: trusted however far the phone's date is off.
      _serverTime = answer.serverTime;
      _sentAt = sentAt;
      _receivedAt = _elapsed();
      _sentPhone = sentPhone;
      final eligible = [for (final r in answer.results) if (!exclude.contains(r.placeId) && beats(r, than)) r];
      // A place that closed on the way here is never shown or loaded.
      final results = [for (final r in eligible) if (!(timed && _hasClosed(r))) timed ? r : r.withoutHours()];
      // Matches were found, but all closed by the cautious clock on the way:
      // "out of date, search again", never "nothing open matched".
      final closedOnTheWay = results.isEmpty && (eligible.isNotEmpty || answer.closedInFlight);
      // For Cheaper / Closer only a server that compared with the card is
      // believed (an older one ignores `than`).
      final trusted = than == null || answer.compared;
      // "No new places" only when such a server says so, or a place we could
      // show was left out as already seen.
      _noNewPlaces = results.isEmpty &&
          ((trusted && answer.noNewPlaces) ||
              answer.results.any((r) => exclude.contains(r.placeId) && beats(r, than)));
      _nothingRelative = results.isEmpty && trusted ? answer.nothing : null;
      // Otherwise nothing beat the card, with no claim about what is open.
      _relativeMiss = results.isEmpty && than != null && _nothingRelative == null && !_noNewPlaces
          ? (than['priceLevel'] != null ? 'cheaper' : 'closer')
          : null;
      _closestOnly = !answer.matched;
      _results = List.unmodifiable(results);
      _intent = answer.intent;
      _searchedAt = now;
      // Nothing fit: the chat lists the closest places instead of presenting
      // one of them as the pick (TASK-UI-5).
      _status = closedOnTheWay
          ? SearchStatus.expired
          : results.isEmpty
              ? SearchStatus.exhausted
              : _closestOnly
                  ? SearchStatus.closest
                  : SearchStatus.showing;
      _markShown();
    } on PlacesSearchException catch (e) {
      if (request != _request) return;
      _error = e.error;
      _status = SearchStatus.failed;
    }
    notifyListeners();
    _loadPhoto();
    openDetails(); // TASK-UI-4: each place shown loads its details by itself
  }

  /// Whether [r] is strictly cheaper (known price) or nearer than [than] asks;
  /// true without [than].
  static bool beats(Restaurant r, Map<String, Object?>? than) {
    if (than == null) return true;
    final price = than['priceLevel'];
    final distance = than['distanceMeters'];
    if (price is int && (r.priceLevel == null || r.priceLevel! >= price)) return false;
    if (distance is int && (r.distanceMeters == null || r.distanceMeters! >= distance)) return false;
    return true;
  }

  /// True while Cravera is reading the craving (the first loading step).
  bool get understanding => _status == SearchStatus.loading && _understanding;
  bool _understanding = false;

  /// What Cravera understood, as short labels ("ramen", "cozy", "nearby"),
  /// once read; empty when it fell back to the guest's own words; null before.
  List<String>? get understood => _status == SearchStatus.loading ? _understood : null;
  List<String>? _understood;

  /// "No": shows the next result from the same answer, without a request.
  void next() {
    if (!checkFresh() || _status != SearchStatus.showing) return;
    _rejections++;
    final id = _results[_index].placeId;
    if (!_rejected.contains(id)) _rejected.add(id);
    // The next place still open; one that closed since the search is
    // skipped before it is shown or its details are loaded.
    var next = _index + 1;
    while (next < _results.length && _hasClosed(_results[next])) {
      next++;
    }
    if (next < _results.length) {
      _index = next;
      _markShown();
    } else {
      _status = SearchStatus.exhausted;
    }
    notifyListeners();
    openDetails(); // only the place now shown; places not reached load nothing
  }

  /// False (and [SearchStatus.expired]) when the results are older than
  /// [freshFor]. Call before showing or acting on a result.
  /// Whether the results are still within [freshFor]. Doesn't change state,
  /// so a screen can read it while building.
  /// When the results on screen were found (null before any).
  DateTime? get searchedAt => _searchedAt;

  bool get isFresh {
    final at = _searchedAt;
    // Gone at the 15 minutes themselves, like a place at its closing moment:
    // the screen's timer fires at that instant and must find them expired
    // (it is not set again for a moment already reached).
    return (at == null || now.difference(at) < freshFor) && !_shownHasClosed && !_listedAllClosed;
  }

  /// Every place the answer could list has closed since: nothing of it is
  /// open now any more.
  bool get _listedAllClosed => _status == SearchStatus.closest && _results.every(_hasClosed);

  /// Google's closing time for the place on screen has passed: it is no
  /// longer open now, whatever the search's age.
  bool get _shownHasClosed => _status == SearchStatus.showing && _hasClosed(_results[_index]);

  /// Google's closing time for [r] has passed (by [now]).
  bool _hasClosed(Restaurant r) {
    final closes = r.closesAt;
    return closes != null && !now.isBefore(closes);
  }

  /// The next moment the screen must look again without any tap: "Closes
  /// soon" begins, the place on screen closes, or the results expire.
  /// Null when nothing is shown.
  DateTime? get nextChange {
    final wait = untilNextChange;
    return wait == null ? null : now.add(wait);
  }

  /// How long until the next change, each judged by the clock its check
  /// uses: expiry, closing and the end of the day by [now] (the latest the
  /// time can be), "Closes soon" by [earliestNow] (the earliest).
  Duration? get untilNextChange {
    final at = _searchedAt;
    if (at == null ||
        (_status != SearchStatus.showing && _status != SearchStatus.exhausted && _status != SearchStatus.closest)) {
      return null;
    }
    // The places on screen: the pick, or the listed closest places.
    final onScreen = _status == SearchStatus.showing ? [_results[_index]] : closestPlaces;
    final late = now;
    final early = earliestNow;
    final waits = [
      at.add(freshFor).difference(late),
      for (final shown in onScreen) ...[
        if (shown.closesAt != null) ...[
          shown.closesAt!.difference(late),
          shown.closesAt!.subtract(closesSoonWithin).difference(early),
        ],
        // Google's "today" line stops at the place's midnight.
        if (shown.dayEndsAt != null) shown.dayEndsAt!.difference(late),
      ],
    ];
    Duration? next;
    for (final w in waits) {
      if (w > Duration.zero && (next == null || w < next)) next = w;
    }
    return next;
  }

  bool checkFresh() {
    final at = _searchedAt;
    if (isFresh) return true;
    if (at == null) return true;
    if (_status == SearchStatus.showing || _status == SearchStatus.exhausted || _status == SearchStatus.closest) {
      _status = SearchStatus.expired;
      _results = const [];
      notifyListeners();
    }
    return false;
  }

  /// Refines the current search with [extra] ("cheaper", "no seafood"). The
  /// server gets [extra] and the current intent, so it changes the search
  /// instead of restarting. Without an intent (the server sent none), the
  /// text is added to the craving as before.
  Future<void> refine(String extra) async {
    final near = _near;
    final added = extra.trim();
    // One request per refine: a second tap while the first is on its way
    // (before the screen has redrawn) sends nothing and adds no bubble.
    if (near == null || added.isEmpty || _status == SearchStatus.loading) return;
    final intent = _intent;
    // Cheaper / Closer mean "than this place" (TASK-006): the server gets the
    // shown place's price or distance and returns only places that beat it.
    // A place without a price can't be beaten on price: the old rule applies.
    final shown = current;
    final word = added.toLowerCase();
    final than = shown == null
        ? null
        : word == 'cheaper' && shown.priceLevel != null
            ? <String, Object?>{'priceLevel': shown.priceLevel}
            : word == 'closer' && shown.distanceMeters != null
                ? <String, Object?>{'distanceMeters': shown.distanceMeters}
                : null;
    _messages = List.unmodifiable([..._messages, added]);
    if (intent == null) {
      final combined = '$_query $added';
      await _run(display: combined, send: combined, previous: null, near: near, exclude: _excludeNow, than: than);
    } else {
      await _run(display: '$_query $added', send: added, previous: intent, near: near, exclude: _excludeNow, than: than);
    }
  }

  /// Runs the same search again, for example after a network error.
  Future<void> retry() async {
    final near = _near;
    if (near == null || _sentQuery.isEmpty || _status == SearchStatus.loading) return;
    // The same request, but never a place said No to since it was sent.
    final exclude = [..._sentExcluded, for (final id in _rejected) if (!_sentExcluded.contains(id)) id];
    await _run(display: _query, send: _sentQuery, previous: _sentIntent, near: near, exclude: exclude, than: _sentThan);
  }

  /// Back to no search. A search still in flight is dropped.
  void reset() {
    _request++;
    _shown.clear();
    _rejected.clear();
    _status = SearchStatus.idle;
    _query = '';
    _messages = const [];
    _sentQuery = '';
    _sentIntent = null;
    _intent = null;
    _near = null;
    _results = const [];
    _index = 0;
    _rejections = 0;
    _error = null;
    _searchedAt = null;
    _photos.clear();
    _avatars.clear();
    _details.clear();
    _gallery.clear();
    _galleryFailed.clear();
    notifyListeners();
  }

  void _fail(PlacesSearchError error) {
    _error = error;
    _status = SearchStatus.failed;
    notifyListeners();
  }
}

enum DetailsStatus { loading, loaded, failed }

/// Where loading one place's details stands.
class DetailsLoad {
  final DetailsStatus status;

  /// Set when [status] is [DetailsStatus.loaded].
  final PlaceDetails? details;
  const DetailsLoad(this.status, [this.details]);
}

/// Wishes Cravera may show as understood (app-owned wording). Anything else
/// the model wrote (a venue name, an invented phrase) is never shown.
const _knownWants = {
  'cozy', 'quick', 'healthy', 'high protein', 'spicy', 'vegetarian', 'vegan', 'gluten free', 'quiet',
  'romantic', 'late night', 'takeout', 'family friendly', 'outdoor seating', 'comfort food', 'light',
  'hearty', 'warm', 'fresh', 'casual', 'upscale', 'date night', 'good for groups', 'breakfast', 'brunch',
  'lunch', 'dinner', 'dessert', 'coffee', 'drinks', 'kid friendly', 'lively', 'noodles', 'soup',
  'grilled', 'fried', 'sweet', 'savory', 'dine in',
};

/// Things to avoid Cravera may show ("no seafood"); others are never shown.
const _knownAvoids = {
  'seafood', 'shellfish', 'fish', 'meat', 'pork', 'beef', 'chicken', 'dairy', 'gluten', 'nuts', 'peanuts',
  'spicy', 'fried food', 'alcohol', 'eggs', 'soy', 'sushi', 'fast food', 'chains', 'crowds', 'noise',
};

/// Cuisines Cravera may show, from the server's allow-listed Places types.
const _knownTypes = {
  'american_restaurant': 'american', 'barbecue_restaurant': 'barbecue', 'brazilian_restaurant': 'brazilian',
  'breakfast_restaurant': 'breakfast', 'brunch_restaurant': 'brunch', 'chinese_restaurant': 'chinese',
  'fast_food_restaurant': 'fast food', 'french_restaurant': 'french', 'greek_restaurant': 'greek',
  'hamburger_restaurant': 'burgers', 'indian_restaurant': 'indian', 'indonesian_restaurant': 'indonesian',
  'italian_restaurant': 'italian', 'japanese_restaurant': 'japanese', 'korean_restaurant': 'korean',
  'lebanese_restaurant': 'lebanese', 'mediterranean_restaurant': 'mediterranean', 'mexican_restaurant': 'mexican',
  'middle_eastern_restaurant': 'middle eastern', 'pizza_restaurant': 'pizza', 'ramen_restaurant': 'ramen',
  'seafood_restaurant': 'seafood', 'spanish_restaurant': 'spanish', 'sushi_restaurant': 'sushi',
  'thai_restaurant': 'thai', 'turkish_restaurant': 'turkish', 'vegan_restaurant': 'vegan',
  'vegetarian_restaurant': 'vegetarian', 'vietnamese_restaurant': 'vietnamese',
};

/// Short labels for what the server understood: cuisine, wishes, what to
/// avoid, price and distance, each only from a fixed list in the app (so a
/// misreading can't show a venue name or invented phrase). Never the search
/// text and never place data.
List<String> understoodLabels(Map<String, Object?> intent) {
  final labels = <String>[];
  final type = _knownTypes[intent['includedType']];
  if (type != null) labels.add(type);
  for (final w in intent['wants'] is List ? intent['wants'] as List : const []) {
    final known = w is String ? w.trim().toLowerCase().replaceAll('-', ' ') : null;
    if (known != null && _knownWants.contains(known) && !labels.contains(known)) labels.add(known);
  }
  for (final a in intent['avoids'] is List ? intent['avoids'] as List : const []) {
    final known = a is String ? a.trim().toLowerCase().replaceAll('-', ' ') : null;
    if (known != null && _knownAvoids.contains(known)) labels.add('no $known');
  }
  final levels = [
    for (final l in intent['priceLevels'] is List ? intent['priceLevels'] as List : const [])
      if (l is int && l >= 1 && l <= 4) l,
  ]..sort();
  if (levels.isNotEmpty) {
    labels.add(levels.first == levels.last ? r'$' * levels.first : '${r'$' * levels.first}–${r'$' * levels.last}');
  }
  if (intent['distance'] == 'near') labels.add('nearby');
  return labels.take(6).toList();
}
