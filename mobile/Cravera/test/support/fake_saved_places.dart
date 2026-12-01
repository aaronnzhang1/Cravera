import 'dart:async';

import 'package:cravera/services/saved_places_service.dart';

/// An in-memory saved_places for one account, with switchable failures. It
/// keeps the database's own rules for the columns the app can't set
/// (TASK-011): the been date, the revision, and the rating cleared when a
/// place goes back to want to go. Fictional data only.
class FakeSavedPlaces implements SavedPlacesService {
  final List<SavedPlace> rows = [];

  /// When set, every change answers this instead of saving.
  SavedOutcome? failWith;

  /// When set, list() waits for it (to test late answers).
  Completer<void>? listGate;
  bool listFails = false;

  /// When set, remove() waits for it (a slow answer).
  Completer<void>? removeGate;
  int listCalls = 0;

  /// The database's clock, for the been date.
  DateTime now = DateTime.utc(2026, 12, 1, 12);

  @override
  Future<List<SavedPlace>?> list() async {
    listCalls++;
    // The read happens now; a gate only delays the answer (a stale snapshot).
    final snapshot = List.of(rows);
    await listGate?.future;
    return listFails ? null : snapshot;
  }

  @override
  Future<SavedOutcome> add(String placeId) async {
    if (failWith != null) return failWith!;
    if (!rows.any((r) => r.placeId == placeId)) rows.insert(0, SavedPlace(placeId: placeId));
    return SavedOutcome.ok;
  }

  @override
  Future<(SavedOutcome, SavedPlace?)> update(
    String placeId, {
    required int revision,
    SavedStatus? status,
    String? note,
    bool clearNote = false,
    int? rating,
    bool clearRating = false,
  }) async {
    if (failWith != null) return (failWith!, null);
    if (rating != null && (rating < 1 || rating > SavedPlace.maxRating)) return (SavedOutcome.invalid, null);
    final i = rows.indexWhere((r) => r.placeId == placeId);
    // Gone, or a newer version is stored: nothing changes.
    if (i < 0 || rows[i].revision != revision) return (SavedOutcome.stale, null);
    final old = rows[i];
    final next = status ?? old.status;
    final leaving = old.status == SavedStatus.been && next != SavedStatus.been;
    final stars = leaving || clearRating ? null : rating ?? old.rating;
    // The table's check: a rating only on a place marked as been.
    if (stars != null && next != SavedStatus.been) return (SavedOutcome.failed, null);
    rows[i] = SavedPlace(
      placeId: placeId,
      status: next,
      note: clearNote ? null : note ?? old.note,
      rating: stars,
      beenAt: next == SavedStatus.been ? old.beenAt ?? now : null,
      revision: old.revision + 1,
    );
    return (SavedOutcome.ok, rows[i]);
  }

  @override
  Future<SavedOutcome> remove(String placeId) async {
    await removeGate?.future;
    if (failWith != null) return failWith!;
    rows.removeWhere((r) => r.placeId == placeId);
    return SavedOutcome.ok;
  }
}
