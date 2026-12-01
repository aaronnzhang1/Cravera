import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Where a saved place sits in the Saved hub.
enum SavedStatus {
  wantToGo('want_to_go'),
  been('been');

  const SavedStatus(this.column);

  /// The value stored in `saved_places.status`.
  final String column;

  static SavedStatus? fromColumn(Object? v) => switch (v) {
        'want_to_go' => SavedStatus.wantToGo,
        'been' => SavedStatus.been,
        _ => null,
      };
}

/// One saved place as stored: the place ID and the person's own data only.
/// Names, addresses and photos are never stored (Google's terms); they are
/// fetched fresh when shown.
class SavedPlace {
  const SavedPlace({
    required this.placeId,
    this.rowId,
    this.status = SavedStatus.wantToGo,
    this.note,
    this.rating,
    this.beenAt,
    this.revision = 0,
  });

  final String placeId;

  /// The stored row's own ID. A place removed and saved again is a new row
  /// whose revision starts again at 0, so a change names the row as well as
  /// its revision. Null only for a bookmark not yet read back.
  final String? rowId;

  final SavedStatus status;
  final String? note;

  /// The person's own rating, 1 to [maxRating]; only on a place marked as
  /// been (TASK-011). Never Google's rating.
  final int? rating;

  /// When the place was marked as been; set by the database, not the app.
  final DateTime? beenAt;

  /// The stored row's version. A change is sent with it, so one made against
  /// an older version changes nothing.
  final int revision;

  /// Same limit as the table check.
  static const maxNoteLength = 500;

  /// Same range as the table check.
  static const maxRating = 5;

  /// Same format as the table check and the Edge Functions.
  static final placeIdFormat = RegExp(r'^[A-Za-z0-9_-]{1,300}$');

  /// The columns [fromRow] reads.
  static const columns = 'id, place_id, status, note, rating, been_at, revision';

  /// A stored row, or null if it isn't one this app can show. A rating
  /// outside the range, or on a place not marked as been, is left out.
  static SavedPlace? fromRow(Map<String, dynamic> row) {
    final id = row['place_id'];
    final status = SavedStatus.fromColumn(row['status']);
    final note = row['note'];
    final rating = row['rating'];
    final beenAt = row['been_at'];
    final revision = row['revision'];
    final rowId = row['id'];
    if (id is! String || !placeIdFormat.hasMatch(id) || status == null) return null;
    final been = status == SavedStatus.been;
    return SavedPlace(
      placeId: id,
      rowId: rowId is String && rowId.isNotEmpty ? rowId : null,
      status: status,
      note: note is String && note.isNotEmpty ? note : null,
      rating: been && rating is int && rating >= 1 && rating <= maxRating ? rating : null,
      beenAt: been && beenAt is String ? DateTime.tryParse(beenAt) : null,
      revision: revision is int && revision >= 0 ? revision : 0,
    );
  }

  SavedPlace copyWith({
    SavedStatus? status,
    String? note,
    bool clearNote = false,
    int? rating,
    bool clearRating = false,
    DateTime? beenAt,
    bool clearBeenAt = false,
    int? revision,
  }) =>
      SavedPlace(
        placeId: placeId,
        rowId: rowId,
        status: status ?? this.status,
        note: clearNote ? null : note ?? this.note,
        rating: clearRating ? null : rating ?? this.rating,
        beenAt: clearBeenAt ? null : beenAt ?? this.beenAt,
        revision: revision ?? this.revision,
      );
}

enum SavedOutcome { ok, invalid, network, failed, notReady, pending, stale }

/// A plain sentence for each failed outcome.
String savedMessage(SavedOutcome outcome) => switch (outcome) {
      SavedOutcome.ok => 'Saved.',
      SavedOutcome.invalid => 'Notes can be up to 500 characters.',
      SavedOutcome.network => 'Couldn’t confirm that change. Saved shows what is stored.',
      SavedOutcome.notReady => 'Still loading your saved places. Try again in a moment.',
      SavedOutcome.pending => 'Your last change is still being confirmed. Try again in a moment.',
      SavedOutcome.failed => 'Couldn’t save right now. Your saved places are as they were.',
      SavedOutcome.stale => 'This place was changed somewhere else. Saved shows what is stored.',
    };

/// Reads and writes the signed-in person's own saved places. RLS limits every
/// call to their rows, and `user_id` is set by the database from the token,
/// so this class never sends one. Screens go through the session, so tests
/// can swap in a fake.
abstract class SavedPlacesService {
  /// All of the person's saved places, newest first; null if they can't be read.
  Future<List<SavedPlace>?> list();

  /// Saves [placeId] as Want to go, answering the stored row. Already saved
  /// counts as ok, with no row.
  Future<(SavedOutcome, SavedPlace?)> add(String placeId);

  /// Changes the status, note and/or rating of a saved place, if the stored
  /// row is still [expected]: the same row (its ID) at the same revision.
  /// Answers the row as stored after the change (the database sets the been
  /// date and the next revision), or [SavedOutcome.stale] when the row has
  /// changed since, or is gone (even if the place was saved again).
  Future<(SavedOutcome, SavedPlace?)> update(
    SavedPlace expected, {
    SavedStatus? status,
    String? note,
    bool clearNote = false,
    int? rating,
    bool clearRating = false,
  });

  /// Removes a saved place, if the stored row is still [expected] (its ID
  /// and revision): a rating or note added elsewhere since, or the place
  /// saved again, is never deleted unseen ([SavedOutcome.stale]).
  Future<SavedOutcome> remove(SavedPlace expected);
}

class SupabaseSavedPlacesService implements SavedPlacesService {
  SupabaseSavedPlacesService(this._client);
  final SupabaseClient _client;

  static const _table = 'saved_places';

  Future<SavedOutcome> _guard(Future<void> Function() call) async {
    try {
      await call();
      return SavedOutcome.ok;
    } on SocketException {
      return SavedOutcome.network;
    } on TimeoutException {
      return SavedOutcome.network;
    } on ClientException {
      return SavedOutcome.network;
    } catch (_) {
      return SavedOutcome.failed;
    }
  }

  @override
  Future<List<SavedPlace>?> list() async {
    try {
      final rows = await _client.from(_table).select(SavedPlace.columns).order('created_at', ascending: false);
      return [for (final r in rows) ?SavedPlace.fromRow(r)];
    } catch (_) {
      return null;
    }
  }

  @override
  Future<(SavedOutcome, SavedPlace?)> add(String placeId) async {
    if (!SavedPlace.placeIdFormat.hasMatch(placeId)) return (SavedOutcome.invalid, null);
    try {
      final row = await _client.from(_table).insert({'place_id': placeId}).select(SavedPlace.columns).single();
      return (SavedOutcome.ok, SavedPlace.fromRow(row));
    } on PostgrestException catch (e) {
      // Already saved (unique per person and place): the result is what was asked.
      return (e.code == '23505' ? SavedOutcome.ok : SavedOutcome.failed, null);
    } on SocketException {
      return (SavedOutcome.network, null);
    } on TimeoutException {
      return (SavedOutcome.network, null);
    } on ClientException {
      return (SavedOutcome.network, null);
    } catch (_) {
      return (SavedOutcome.failed, null);
    }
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
    final rowId = expected.rowId;
    final columns = <String, Object?>{
      if (status != null) 'status': status.column,
      if (clearNote) 'note': null,
      if (!clearNote && note != null) 'note': note.trim().isEmpty ? null : note.trim(),
      if (clearRating) 'rating': null,
      if (!clearRating && rating != null) 'rating': rating,
    };
    final text = columns['note'];
    final stars = columns['rating'];
    if (columns.isEmpty ||
        (text is String && text.runes.length > SavedPlace.maxNoteLength) ||
        (stars is int && (stars < 1 || stars > SavedPlace.maxRating))) {
      return (SavedOutcome.invalid, null);
    }
    // A row not yet read back can't be named: read the list again first.
    if (rowId == null) return (SavedOutcome.stale, null);
    try {
      // Only if it is still the row, and the version, this change was made against.
      final rows = await _client
          .from(_table)
          .update(columns)
          .eq('id', rowId)
          .eq('place_id', expected.placeId)
          .eq('revision', expected.revision)
          .select(SavedPlace.columns);
      // No row back: changed since (by another phone, or a write of this
      // one that answered late), removed, or not this person's (RLS).
      if (rows.isEmpty) return (SavedOutcome.stale, null);
      final place = SavedPlace.fromRow(rows.first);
      return place == null ? (SavedOutcome.failed, null) : (SavedOutcome.ok, place);
    } on SocketException {
      return (SavedOutcome.network, null);
    } on TimeoutException {
      return (SavedOutcome.network, null);
    } on ClientException {
      return (SavedOutcome.network, null);
    } catch (_) {
      return (SavedOutcome.failed, null);
    }
  }

  @override
  Future<SavedOutcome> remove(SavedPlace expected) async {
    final rowId = expected.rowId;
    if (rowId == null) return SavedOutcome.stale;
    var deleted = false;
    final outcome = await _guard(() async {
      final rows = await _client
          .from(_table)
          .delete()
          .eq('id', rowId)
          .eq('place_id', expected.placeId)
          .eq('revision', expected.revision)
          .select('id');
      deleted = rows.isNotEmpty;
    });
    return outcome == SavedOutcome.ok && !deleted ? SavedOutcome.stale : outcome;
  }
}
