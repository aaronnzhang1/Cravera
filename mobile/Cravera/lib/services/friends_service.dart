import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Where a person stands with the signed-in person (TASK-015 F1).
enum FriendKind { friend, incoming, outgoing }

/// One friend or request, as `list_friends` answers it. The other person's
/// name comes only for a friend or someone who asked; a request you sent
/// shows just the username you typed.
class FriendEntry {
  const FriendEntry({required this.id, required this.kind, this.username, this.displayName});

  /// The friendship's ID: used to answer or remove it. The server checks
  /// the caller is in that row, so the ID itself grants nothing.
  final String id;
  final FriendKind kind;
  final String? username;
  final String? displayName;

  /// What the list shows first.
  String get title => displayName ?? (username != null ? '@$username' : 'A Cravera friend');

  static FriendEntry? fromRow(Map<String, dynamic> row) {
    final id = row['id'];
    final kind = switch (row['kind']) {
      'friend' => FriendKind.friend,
      'incoming' => FriendKind.incoming,
      'outgoing' => FriendKind.outgoing,
      _ => null,
    };
    if (id is! String || kind == null) return null;
    final username = row['username'];
    final name = row['display_name'];
    return FriendEntry(
      id: id,
      kind: kind,
      username: username is String ? username : null,
      displayName: name is String && name.trim().isNotEmpty ? name.trim() : null,
    );
  }
}

/// Same rule as the `profiles.username` check: 3–20 of a–z, 0–9 and _.
final usernameFormat = RegExp(r'^[a-z0-9_]{3,20}$');

/// How usernames are stored: trimmed and lowercase.
String normalizeUsername(String text) => text.trim().toLowerCase();

/// What a friends call came to. The server answers the first group itself.
enum FriendOutcome {
  ok,
  sent,
  accepted,
  declined,
  removed,
  already,
  notFound,
  self,
  needUsername,
  taken,
  changed,
  gone,
  invalid,
  limited,
  network,
  failed,
}

/// A plain sentence for each outcome.
String friendMessage(FriendOutcome outcome) => switch (outcome) {
  FriendOutcome.ok => 'Saved.',
  FriendOutcome.sent => 'Request sent.',
  FriendOutcome.accepted => 'You’re now friends.',
  FriendOutcome.declined => 'Request declined.',
  FriendOutcome.removed => 'Removed.',
  FriendOutcome.already => 'You’ve already asked them, or you’re already friends.',
  FriendOutcome.notFound => 'No one has that username. Check the spelling: it has to match exactly.',
  FriendOutcome.self => 'That’s your own username.',
  FriendOutcome.needUsername => 'Pick a username first, so they can see who’s asking.',
  FriendOutcome.taken => 'That username is taken. Try another.',
  FriendOutcome.changed => 'Your username was changed somewhere else. Showing what’s saved now.',
  FriendOutcome.gone => 'That request is no longer there.',
  FriendOutcome.invalid => 'Usernames are 3 to 20 letters, numbers or _.',
  FriendOutcome.limited => 'That’s a lot of tries. Wait a while, then try again.',
  FriendOutcome.network => 'Couldn’t confirm that. Try again when you’re online.',
  FriendOutcome.failed => 'Couldn’t do that right now. Try again later.',
};

/// The signed-in person's username, friends and requests. Every call goes
/// through a database function that takes the caller from the access token,
/// so this class never sends a user ID. Nothing here is logged.
abstract class FriendsService {
  /// Friends and requests, newest first; null if they can't be read.
  Future<List<FriendEntry>?> list();

  /// Sets the username, or clears it with null.
  /// Only if the stored revision is still [revision], so a late write can't
  /// undo a later one. A new name clears the requests waiting for you.
  Future<FriendOutcome> setUsername(String? username, {required int revision});

  /// Asks the person with exactly [username].
  Future<FriendOutcome> send(String username);

  /// Accepts or declines a request made to you.
  Future<FriendOutcome> respond(String id, {required bool accept});

  /// Removes a friend (or any request with you in it).
  Future<FriendOutcome> remove(String id);

  /// Cancels a request you sent, only while it is still pending: one the
  /// other person just accepted answers [FriendOutcome.gone] and is kept.
  Future<FriendOutcome> cancel(String id);
}

class SupabaseFriendsService implements FriendsService {
  SupabaseFriendsService(this._client);
  final SupabaseClient _client;

  static const _timeout = Duration(seconds: 10);

  static FriendOutcome _fromAnswer(Object? answer) => switch (answer) {
    'ok' => FriendOutcome.ok,
    'sent' => FriendOutcome.sent,
    'accepted' => FriendOutcome.accepted,
    'declined' => FriendOutcome.declined,
    'removed' => FriendOutcome.removed,
    'already' => FriendOutcome.already,
    'not_found' => FriendOutcome.notFound,
    'self' => FriendOutcome.self,
    'need_username' => FriendOutcome.needUsername,
    'taken' => FriendOutcome.taken,
    'changed' => FriendOutcome.changed,
    'invalid' => FriendOutcome.invalid,
    'limited' => FriendOutcome.limited,
    _ => FriendOutcome.failed,
  };

  Future<FriendOutcome> _call(String fn, Map<String, Object?> params) async {
    try {
      return _fromAnswer(await _client.rpc<dynamic>(fn, params: params).timeout(_timeout));
    } on SocketException {
      return FriendOutcome.network;
    } on TimeoutException {
      return FriendOutcome.network;
    } on ClientException {
      return FriendOutcome.network;
    } catch (_) {
      return FriendOutcome.failed;
    }
  }

  @override
  Future<List<FriendEntry>?> list() async {
    try {
      final rows = await _client.rpc<List<dynamic>>('list_friends').timeout(_timeout);
      return [
        for (final row in rows)
          if (row is Map<String, dynamic>) ?FriendEntry.fromRow(row),
      ];
    } catch (_) {
      return null;
    }
  }

  @override
  Future<FriendOutcome> setUsername(String? username, {required int revision}) =>
      _call('set_username', {'p_username': username, 'p_revision': revision});

  @override
  Future<FriendOutcome> send(String username) => _call('send_friend_request', {'p_username': username});

  @override
  Future<FriendOutcome> respond(String id, {required bool accept}) =>
      _call('respond_friend_request', {'p_id': id, 'p_accept': accept}).then(_gone);

  @override
  Future<FriendOutcome> remove(String id) => _call('remove_friendship', {'p_id': id}).then(_gone);

  @override
  Future<FriendOutcome> cancel(String id) => _call('cancel_friend_request', {'p_id': id}).then(_gone);

  /// For a row the person saw on screen, "not found" means it was answered
  /// or removed meanwhile, not a mistyped username.
  static FriendOutcome _gone(FriendOutcome o) => o == FriendOutcome.notFound ? FriendOutcome.gone : o;
}
