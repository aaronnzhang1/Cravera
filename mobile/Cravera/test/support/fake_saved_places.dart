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

  /// Each inserted row gets a new ID, as the table's does.
  int _ids = 0;

  @override
  Future<List<SavedPlace>?> list() async {
    listCalls++;
    // The read happens now; a gate only delays the answer (a stale snapshot).
    final snapshot = List.of(rows);
    await listGate?.future;
    return listFails ? null : snapshot;
  }

  @override
  Future<(SavedOutcome, SavedPlace?)> add(String placeId) async {
    if (failWith != null) return (failWith!, null);
    if (rows.any((r) => r.placeId == placeId)) return (SavedOutcome.ok, null);
    final row = SavedPlace(placeId: placeId, rowId: 'fake-row-${++_ids}');
    rows.insert(0, row);
    return (SavedOutcome.ok, row);
  }

  @override
  Future<(SavedOutcome, SavedPlace?)> update(
    SavedPlace expected, {
    SavedStatus? status,
    String? note,
    bool clearNote = false,
    int? rating,
    bool clearRating = false,
  }) async {
    if (failWith != null) return (failWith!, null);
    if (rating != null && (rating < 1 || rating > SavedPlace.maxRating)) return (SavedOutcome.invalid, null);
    final placeId = expected.placeId;
    final i = rows.indexWhere((r) => r.placeId == placeId);
    // Gone, saved again as a new row, or a newer version is stored: nothing
    // changes. (Rows a test puts in directly have no ID on either side.)
    if (i < 0 || rows[i].rowId != expected.rowId || rows[i].revision != expected.revision) return (SavedOutcome.stale, null);
    final old = rows[i];
    final next = status ?? old.status;
    final leaving = old.status == SavedStatus.been && next != SavedStatus.been;
    final stars = leaving || clearRating ? null : rating ?? old.rating;
    // The table's check: a rating only on a place marked as been.
    if (stars != null && next != SavedStatus.been) return (SavedOutcome.failed, null);
    rows[i] = SavedPlace(
      placeId: placeId,
      rowId: old.rowId,
      status: next,
      note: clearNote ? null : note ?? old.note,
      rating: stars,
      beenAt: next == SavedStatus.been ? old.beenAt ?? now : null,
      revision: old.revision + 1,
    );
    return (SavedOutcome.ok, rows[i]);
  }

  @override
  Future<SavedOutcome> remove(SavedPlace expected) async {
    await removeGate?.future;
    if (failWith != null) return failWith!;
    final i = rows.indexWhere((r) => r.placeId == expected.placeId);
    // Gone, saved again, or changed since: nothing is deleted.
    if (i < 0 || rows[i].rowId != expected.rowId || rows[i].revision != expected.revision) return SavedOutcome.stale;
    rows.removeAt(i);
    return SavedOutcome.ok;
  }
}
