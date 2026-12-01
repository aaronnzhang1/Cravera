import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/place_details.dart';
import 'places_service.dart';
import 'saved_places_service.dart';

enum SavedLoadStatus { idle, loading, loaded, failed }

/// Fresh basics for one saved place, from the `saved-places` function. Never
/// stored: fetched each time Saved opens (Google's terms).
class SavedBasics {
  const SavedBasics({
    required this.placeId,
    this.name,
    this.address,
    this.city,
    this.latitude,
    this.longitude,
    this.cuisine,
    this.photo,
    this.missing = false,
  });

  final String placeId;
  final String? name;
  final String? address;
  final String? city;
  final double? latitude;
  final double? longitude;

  /// Google's name for the place's main type ("Thai Restaurant"); null from
  /// an older server.
  final String? cuisine;

  /// The place's first photo with its authors; the image comes from
  /// `place-photo` and is fetched only where it is shown.
  final DetailPhoto? photo;

  /// Google no longer knows this place (closed for good or removed).
  final bool missing;

  bool get failed => name == null;
}

/// Google's hours now for a saved place ("Open now from your list",
/// TASK-011 PR 3). Every time comes from the server, worked out with the
/// place's own time zone.
class SavedHours {
  const SavedHours({
    required this.placeId,
    this.openNow,
    this.priceLevel,
    this.closesAt,
    this.closesLocal,
    this.hoursDate,
    this.dayEndsAt,
    this.hoursToday,
    this.serverTime,
  });

  final String placeId;

  /// The server's clock when it answered: the phone's own may be wrong.
  final DateTime? serverTime;

  /// Google's word; null when it gave none.
  final bool? openNow;
  final String? priceLevel;
  final DateTime? closesAt;
  final String? closesLocal;
  final String? hoursDate;
  final DateTime? dayEndsAt;
  final String? hoursToday;

  static String? _text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;

  factory SavedHours.fromJson(Map<String, dynamic> j, {DateTime? serverTime}) => SavedHours(
        placeId: j['placeId'] as String,
        serverTime: serverTime,
        openNow: j['openNow'] is bool ? j['openNow'] as bool : null,
        priceLevel: _text(j['priceLevel']),
        closesAt: DateTime.tryParse(_text(j['closesAt']) ?? ''),
        closesLocal: _text(j['closesLocal']),
        hoursDate: _text(j['hoursDate']),
        dayEndsAt: DateTime.tryParse(_text(j['dayEndsAt']) ?? ''),
        hoursToday: _text(j['hoursToday']),
      );
}

/// The signed-in person's saved places (TASK-004): their rows, and the fresh
/// basics shown for them. Every call is bound to the account it started for:
/// an answer that arrives after a sign-out or account switch is dropped, so
/// one person's places never show for another.
class SavedHub extends ChangeNotifier {
  SavedHub({this.service, this.places, this.accessToken, this.writeTimeout = const Duration(seconds: 10)});

  /// How long a change waits for the server before it counts as a lost answer.
  final Duration writeTimeout;

  /// Null when the app has no Supabase key; tests pass a fake.
  final SavedPlacesService? service;
  final PlacesService? places;

  /// The signed-in person's current access token, for the `saved-places`
  /// function (it reads their own rows with it).
  final String? Function()? accessToken;

  /// Counts confirmed or possibly-applied changes, so a list read that started
  /// before one can't overwrite it when it answers later.
  int _changes = 0;

  /// Numbers list reads: only the newest one's answer is applied, so an
  /// older snapshot that answers late can't replace a fresher one.
  int _readRequest = 0;

  /// The write on its way, if any. Writes go one at a time, each waiting
  /// until the previous one has really settled (not just timed out on
  /// screen), so an older write can never land after a newer one.
  Future<void> _lastWrite = Future.value();

  /// Writes whose answer timed out and that haven't settled yet.
  int _unresolved = 0;

  String? _account;
  int _generation = 0;

  /// Changes whenever the account changes (sign-in, sign-out, switch), so a
  /// screen can tell that what it opened belonged to the previous one.
  int get generation => _generation;

  SavedLoadStatus _status = SavedLoadStatus.idle;
  SavedLoadStatus get status => _status;

  List<SavedPlace> _items = const [];

  /// Saved places, newest first.
  List<SavedPlace> get items => _items;

  List<SavedPlace> byStatus(SavedStatus s) => [for (final p in _items) if (p.status == s) p];

  bool contains(String placeId) => _items.any((p) => p.placeId == placeId);

  final Map<String, SavedBasics> _basics = {};
  SavedBasics? basics(String placeId) => _basics[placeId];

  SavedLoadStatus _basicsStatus = SavedLoadStatus.idle;
  SavedLoadStatus get basicsStatus => _basicsStatus;

  /// Hours for the nearest Want to go places (TASK-011 PR 3). Every time
  /// here is measured on [elapsed], a clock that only runs forward (the
  /// phone's wall clock can be wrong or be changed), from the moment the
  /// request was sent. Each lookup is a paid Google call (Enterprise), so an
  /// answer is kept for [hoursFresh].
  final Map<String, (SavedHours, Duration)> _hours = {};
  final Set<String> _hoursLoading = {};
  static const hoursFresh = Duration(minutes: 15);

  /// Places whose hours couldn't be had (no answer, a refusal, or left out),
  /// with when: not asked for again until [hoursRetryAfter] has passed, so a
  /// lasting failure never turns redraws into a stream of requests.
  final Map<String, Duration> _hoursFailed = {};
  static const hoursRetryAfter = Duration(minutes: 5);

  final Stopwatch _watch = Stopwatch()..start();

  /// Time since this hub started, on a clock that only runs forward; tests
  /// replace it.
  late Duration Function() elapsed = () => _watch.elapsed;

  SavedHours? hours(String placeId) {
    final h = _hours[placeId];
    return h == null || elapsed() - h.$2 > hoursFresh ? null : h.$1;
  }

  /// The latest the server's clock can read now, for [placeId]'s hours: its
  /// time when it answered, plus all the time since the request was sent
  /// (which includes the trip). Null without a server time.
  DateTime? hoursServerNow(String placeId) {
    final h = _hours[placeId];
    final server = h?.$1.serverTime;
    return h == null || server == null ? null : server.add(elapsed() - h.$2);
  }

  /// How long until [placeId]'s hours stop being fresh.
  Duration? hoursExpiresIn(String placeId) {
    final h = _hours[placeId];
    return h == null ? null : hoursFresh - (elapsed() - h.$2);
  }

  /// How long until [placeId] may be asked for again after a failure.
  Duration? hoursRetryIn(String placeId) {
    final failed = _hoursFailed[placeId];
    return failed == null ? null : hoursRetryAfter - (elapsed() - failed);
  }

  /// Asks for the hours of [placeIds] (at most 3) that aren't here and fresh
  /// or on their way, in one request.
  Future<void> loadHours(List<String> placeIds) async {
    final p = places;
    final account = _account;
    final token = accessToken?.call();
    if (p == null || account == null || token == null) return;
    bool coolingDown(String id) => (hoursRetryIn(id) ?? Duration.zero) > Duration.zero;
    final ask = [
      for (final id in placeIds.take(3))
        if (hours(id) == null && !_hoursLoading.contains(id) && contains(id) && !coolingDown(id)) id,
    ];
    if (ask.isEmpty) return;
    final generation = _generation;
    final sent = elapsed();
    _hoursLoading.addAll(ask);
    final answer = await p.savedHours(accessToken: token, placeIds: ask);
    if (!_current(generation, account)) return;
    _hoursLoading.removeAll(ask);
    final got = {for (final h in answer ?? const <SavedHours>[]) h.placeId: h};
    for (final id in ask) {
      final h = got[id];
      if (h != null) {
        _hours[id] = (h, sent);
        _hoursFailed.remove(id);
      } else {
        // No answer, or left out of it: wait before asking again.
        _hoursFailed[id] = elapsed();
      }
    }
    notifyListeners();
  }

  /// Photo images for Been cards (TASK-011 PR 2), by photo name: kept while
  /// the app is open, so each is asked for once (each is a paid Google call),
  /// and only when its card is shown.
  final Map<String, Uint8List> _photos = {};
  final Set<String> _photoLoading = {};
  final Set<String> _photoFailed = {};

  Uint8List? photo(String name) => _photos[name];
  bool photoFailed(String name) => _photoFailed.contains(name);

  /// Asks for [name]'s image unless it is here, on its way, or failed (a
  /// failed one only on [retry]).
  void loadPhoto(String name, {bool retry = false}) {
    final p = places;
    if (p == null || _photos.containsKey(name) || _photoLoading.contains(name)) return;
    if (_photoFailed.contains(name) && !retry) return;
    _photoFailed.remove(name);
    _photoLoading.add(name);
    final generation = _generation;
    p.photoBytes(name).then((bytes) {
      if (generation != _generation) return;
      _photoLoading.remove(name);
      bytes == null ? _photoFailed.add(name) : _photos[name] = bytes;
      notifyListeners();
    }, onError: (_) {
      if (generation != _generation) return;
      _photoLoading.remove(name);
      _photoFailed.add(name);
      notifyListeners();
    });
  }

  /// A photo whose bytes aren't a readable image: shown as failed.
  void photoBroken(String name) {
    if (_photos.remove(name) == null) return;
    _photoFailed.add(name);
    notifyListeners();
  }

  /// The most places the list fetches basics for (the function's limit).
  static const maxPlaces = 50;

  /// Follows the signed-in account: clears everything of the previous one and
  /// loads the new one's places. Null for guests and signed out.
  void switchAccount(String? accountId) {
    if (accountId == _account) return;
    _account = accountId;
    _generation++;
    _lastWrite = Future.value();
    _unresolved = 0;
    _items = const [];
    _basics.clear();
    _photos.clear();
    _photoLoading.clear();
    _hours.clear();
    _hoursLoading.clear();
    _hoursFailed.clear();
    _photoFailed.clear();
    _status = SavedLoadStatus.idle;
    _basicsStatus = SavedLoadStatus.idle;
    notifyListeners();
    if (accountId != null) unawaited(load());
  }

  bool _current(int generation, String? account) => generation == _generation && account == _account;

  /// Loads the person's saved places (again after a failure).
  Future<void> load() async {
    final s = service;
    final account = _account;
    if (s == null || account == null) return;
    final generation = _generation;
    final changesBefore = _changes;
    final read = ++_readRequest;
    if (_status != SavedLoadStatus.loaded) _status = SavedLoadStatus.loading;
    notifyListeners();
    final list = await s.list().timeout(const Duration(seconds: 10), onTimeout: () => null);
    if (!_current(generation, account) || read != _readRequest) return;
    if (list != null && _changes != changesBefore) {
      // A change landed while this read was on its way: it may not include
      // it. Read again rather than show an older snapshot.
      return load();
    }
    if (list == null) {
      // Keep what is known; before the first load nothing can be toggled.
      if (_status != SavedLoadStatus.loaded) _status = SavedLoadStatus.failed;
    } else {
      _items = list;
      _status = SavedLoadStatus.loaded;
    }
    notifyListeners();
  }

  /// Fetches fresh basics for the saved places (when Saved opens): one
  /// request for at most [maxPlaces] places. Rows that fail show as failed.
  Future<void> loadBasics() async {
    final p = places;
    final account = _account;
    final token = accessToken?.call();
    if (p == null || account == null || token == null || _items.isEmpty || _basicsStatus == SavedLoadStatus.loading) return;
    final generation = _generation;
    _basicsStatus = SavedLoadStatus.loading;
    notifyListeners();
    final answer = await p.savedBasics(accessToken: token);
    if (!_current(generation, account)) return;
    if (answer == null) {
      _basicsStatus = SavedLoadStatus.failed;
    } else {
      for (final b in answer) {
        _basics[b.placeId] = b;
      }
      _basicsStatus = SavedLoadStatus.loaded;
    }
    notifyListeners();
  }

  /// Runs one change for the current account and applies [onOk] only if the
  /// server confirmed it and the account is still the same. Nothing can be
  /// changed before the list has loaded (whether a place is saved isn't
  /// known yet). A lost answer may still have been applied: the list is read
  /// again so the screen shows what is stored.
  Future<SavedOutcome> _change(Future<SavedOutcome> Function(SavedPlacesService s) call, void Function() onOk) async {
    final s = service;
    final account = _account;
    if (s == null || account == null) return SavedOutcome.failed;
    if (_status != SavedLoadStatus.loaded) return SavedOutcome.notReady;
    final generation = _generation;
    // A change whose answer was lost is still unconfirmed: don't queue more
    // behind it (they could wait forever); ask the person to try again soon.
    if (_unresolved > 0) return SavedOutcome.pending;
    final before = _lastWrite;
    final settled = Completer<void>();
    _lastWrite = settled.future;
    var waitedTooLong = false;
    await before.timeout(writeTimeout, onTimeout: () => waitedTooLong = true);
    if (waitedTooLong || !_current(generation, account)) {
      settled.complete();
      return waitedTooLong ? SavedOutcome.pending : SavedOutcome.failed;
    }
    final write = call(s);
    unawaited(write.then((_) {}, onError: (_) {}).whenComplete(settled.complete));
    // A write that times out keeps running: when it finally settles (either
    // way) the list is read again, so a late commit still shows.
    var timedOut = false;
    final outcome = await write.timeout(writeTimeout, onTimeout: () {
      timedOut = true;
      return SavedOutcome.network;
    });
    if (timedOut) {
      _unresolved++;
      unawaited(write.then((_) {}, onError: (_) {}).whenComplete(() {
        if (_generation == generation) _unresolved--;
      }));
      unawaited(write.then((_) {
        if (_current(generation, account)) {
          _changes++;
          unawaited(load());
        }
      }, onError: (_) {}));
    }
    if (!_current(generation, account)) return SavedOutcome.failed;
    if (outcome == SavedOutcome.ok) {
      _changes++;
      onOk();
      notifyListeners();
    } else if (outcome == SavedOutcome.network || outcome == SavedOutcome.stale) {
      // A lost answer may have been applied; a stale one means the stored row
      // is newer than this screen's: either way, read what is stored.
      _changes++;
      unawaited(load());
    }
    return outcome;
  }

  /// Saves [placeId] as Want to go (the bookmark on the pick).
  Future<SavedOutcome> add(String placeId) {
    SavedPlace? stored;
    return _change((s) async {
      final (outcome, place) = await s.add(placeId);
      stored = place;
      return outcome;
    }, () {
      final place = stored;
      if (place != null) {
        _items = [place, for (final p in _items) if (p.placeId != placeId) p];
      } else if (!contains(placeId)) {
        // Already saved, but not on this screen's list: show it, and read the
        // list for its stored row (a change needs the row's ID).
        _items = [SavedPlace(placeId: placeId), ..._items];
        unawaited(load());
      }
    });
  }

  /// Removes a saved place: [expected] is the row as the screen showed it;
  /// without it, the row this hub has now. Only that version is deleted.
  Future<SavedOutcome> remove(String placeId, {SavedPlace? expected}) {
    // Bound now, at the tap: a list read that lands while an earlier write
    // is still pending must not make this delete a newer row.
    final atTap = expected ?? _row(placeId);
    return _change((s) async {
      // Not in the list at the tap: a save of it still pending (save, then
      // unsave at once), so the row is the one that save made.
      final row = atTap ?? _row(placeId);
      if (row == null || row.placeId != placeId) return SavedOutcome.failed;
      return s.remove(row);
    }, () {
      _items = [for (final p in _items) if (p.placeId != placeId) p];
      _basics.remove(placeId);
    });
  }

  SavedPlace? _row(String placeId) => _items.where((p) => p.placeId == placeId).firstOrNull;

  /// One change to a saved place, sent with the row it was made against, and
  /// answered with the row as the database stored it (it sets the been date
  /// and the next revision, and clears the rating when a place goes back to
  /// want to go). [expected] is the row as the screen showed it, when the
  /// person decided on what they saw (a confirmation): the change then
  /// applies to that version only, never to a newer one read meanwhile.
  /// Without it, the row this hub has now.
  Future<SavedOutcome> _update(
    String placeId,
    SavedPlace? expected,
    Future<(SavedOutcome, SavedPlace?)> Function(SavedPlacesService s, SavedPlace row) send,
  ) {
    SavedPlace? stored;
    // Bound now, at the tap, as for remove.
    final atTap = expected ?? _row(placeId);
    return _change((s) async {
      final row = atTap ?? _row(placeId);
      if (row == null || row.placeId != placeId) return SavedOutcome.failed;
      final (outcome, place) = await send(s, row);
      stored = place;
      return outcome;
    }, () {
      final place = stored;
      if (place != null) _replace(placeId, (_) => place);
    });
  }

  Future<SavedOutcome> setStatus(String placeId, SavedStatus status, {SavedPlace? expected}) =>
      _update(placeId, expected, (s, row) => s.update(row, status: status));

  Future<SavedOutcome> setNote(String placeId, String note, {SavedPlace? expected}) {
    final trimmed = note.trim();
    return _update(
      placeId,
      expected,
      (s, row) => trimmed.isEmpty ? s.update(row, clearNote: true) : s.update(row, note: trimmed),
    );
  }

  /// The person's own rating of a place they have been to; null clears it.
  Future<SavedOutcome> setRating(String placeId, int? rating, {SavedPlace? expected}) => _update(
        placeId,
        expected,
        (s, row) => rating == null ? s.update(row, clearRating: true) : s.update(row, rating: rating),
      );

  void _replace(String placeId, SavedPlace Function(SavedPlace) f) {
    _items = [for (final p in _items) p.placeId == placeId ? f(p) : p];
  }
}
