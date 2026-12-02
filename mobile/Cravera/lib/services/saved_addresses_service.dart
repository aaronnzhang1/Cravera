import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Home, Work, or a place with the person's own name (TASK-009b).
enum AddressKind {
  home('home'),
  work('work'),
  other('other');

  const AddressKind(this.column);

  /// The value stored in `saved_addresses.kind`.
  final String column;

  static AddressKind? fromColumn(Object? v) => switch (v) {
        'home' => AddressKind.home,
        'work' => AddressKind.work,
        'other' => AddressKind.other,
        _ => null,
      };
}

/// A saved place to search from: Google's place ID and the person's own
/// label only. Its coordinates and address are fetched fresh when used
/// (Google's terms don't allow storing them).
class SavedAddress {
  const SavedAddress({required this.id, required this.kind, required this.label, required this.placeId});

  final String id;
  final AddressKind kind;
  final String label;
  final String placeId;

  /// Same limits as the table checks.
  static const maxLabelLength = 40;
  static const maxAddresses = 10;
  static final placeIdFormat = RegExp(r'^[A-Za-z0-9_-]{1,300}$');

  static const columns = 'id, kind, label, place_id';

  /// A stored row, or null if it isn't one this app can use.
  static SavedAddress? fromRow(Map<String, dynamic> row) {
    final id = row['id'];
    final kind = AddressKind.fromColumn(row['kind']);
    final label = row['label'];
    final placeId = row['place_id'];
    if (id is! String || kind == null || label is! String || label.trim().isEmpty) return null;
    if (placeId is! String || !placeIdFormat.hasMatch(placeId)) return null;
    return SavedAddress(id: id, kind: kind, label: label.trim(), placeId: placeId);
  }
}

enum AddressOutcome { ok, taken, full, invalid, network, failed }

/// A plain sentence for each failed outcome.
String addressMessage(AddressOutcome outcome) => switch (outcome) {
      AddressOutcome.ok => 'Saved.',
      AddressOutcome.taken => 'You already have one saved. Remove it in Profile first.',
      AddressOutcome.full => 'You can save up to ${SavedAddress.maxAddresses} places. Remove one in Profile first.',
      AddressOutcome.invalid => 'Names can be up to ${SavedAddress.maxLabelLength} characters.',
      AddressOutcome.network => 'Couldn’t confirm that change. Try again when you’re online.',
      AddressOutcome.failed => 'Couldn’t save right now. Try again later.',
    };

/// Reads and writes the signed-in person's own saved addresses. RLS limits
/// every call to their rows, and `user_id` is set by the database from the
/// token, so this class never sends one. Nothing here is logged.
abstract class SavedAddressesService {
  /// All of the person's saved addresses, oldest first; null if they can't be read.
  Future<List<SavedAddress>?> list();

  /// Saves a place, answering the stored row.
  Future<(AddressOutcome, SavedAddress?)> add(AddressKind kind, String label, String placeId);

  /// Removes one.
  Future<AddressOutcome> remove(String id);
}

class SupabaseSavedAddressesService implements SavedAddressesService {
  SupabaseSavedAddressesService(this._client);
  final SupabaseClient _client;

  static const _table = 'saved_addresses';

  @override
  Future<List<SavedAddress>?> list() async {
    try {
      final rows = await _client.from(_table).select(SavedAddress.columns).order('created_at');
      return [for (final r in rows) ?SavedAddress.fromRow(r)];
    } catch (_) {
      return null;
    }
  }

  @override
  Future<(AddressOutcome, SavedAddress?)> add(AddressKind kind, String label, String placeId) async {
    final name = label.trim();
    if (name.isEmpty || name.runes.length > SavedAddress.maxLabelLength || !SavedAddress.placeIdFormat.hasMatch(placeId)) {
      return (AddressOutcome.invalid, null);
    }
    try {
      final row = await _client
          .from(_table)
          .insert({'kind': kind.column, 'label': name, 'place_id': placeId})
          .select(SavedAddress.columns)
          .single();
      final saved = SavedAddress.fromRow(row);
      return saved == null ? (AddressOutcome.failed, null) : (AddressOutcome.ok, saved);
    } on PostgrestException catch (e) {
      // One Home and one Work (unique), and at most 10 (the label is checked above).
      return (e.code == '23505' ? AddressOutcome.taken : e.code == '23514' ? AddressOutcome.full : AddressOutcome.failed, null);
    } on SocketException {
      return (AddressOutcome.network, null);
    } on TimeoutException {
      return (AddressOutcome.network, null);
    } on ClientException {
      return (AddressOutcome.network, null);
    } catch (_) {
      return (AddressOutcome.failed, null);
    }
  }

  @override
  Future<AddressOutcome> remove(String id) async {
    try {
      await _client.from(_table).delete().eq('id', id);
      return AddressOutcome.ok;
    } on SocketException {
      return AddressOutcome.network;
    } on TimeoutException {
      return AddressOutcome.network;
    } on ClientException {
      return AddressOutcome.network;
    } catch (_) {
      return AddressOutcome.failed;
    }
  }
}
