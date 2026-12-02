import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/units.dart' show DistanceUnit, maxRadiusMeters;

/// The signed-in person's own settings, from their `profiles` row.
class Profile {
  const Profile({
    required this.displayName,
    this.dietaryPreferences = const [],
    this.defaultRadiusMeters = Profile.defaultRadius,
    this.distanceUnit,
    this.username,
    this.usernameRev = 0,
  });

  final String displayName;
  final List<String> dietaryPreferences;
  final int defaultRadiusMeters;

  /// Miles or km as the person chose (TASK-010); null: the phone's region.
  final DistanceUnit? distanceUnit;

  /// How friends add this person (TASK-015); null until they pick one. Set
  /// only through FriendsService.setUsername, never by [ProfileService.save].
  final String? username;

  /// Goes up with every username change (`profiles.username_rev`): a change
  /// is written only if it still matches, so a late one can't undo a later one.
  final int usernameRev;

  /// This profile after a confirmed username change (the revision goes up).
  Profile withUsername(String? username) => Profile(
        displayName: displayName,
        dietaryPreferences: dietaryPreferences,
        defaultRadiusMeters: defaultRadiusMeters,
        distanceUnit: distanceUnit,
        username: username,
        usernameRev: usernameRev + 1,
      );

  /// Same limits as the `profiles` table checks.
  static const maxNameLength = 60;
  static const defaultRadius = 5000;

  /// The choices the app offers. Stored as these exact strings.
  static const dietaryChoices = [
    'vegetarian',
    'vegan',
    'gluten-free',
    'dairy-free',
    'nut-free',
    'halal',
    'kosher',
    'no pork',
    'no shellfish',
  ];

  @override
  bool operator ==(Object other) =>
      other is Profile &&
      other.displayName == displayName &&
      other.defaultRadiusMeters == defaultRadiusMeters &&
      other.distanceUnit == distanceUnit &&
      other.username == username &&
      other.usernameRev == usernameRev &&
      other.dietaryPreferences.join('|') == dietaryPreferences.join('|');

  @override
  int get hashCode => Object.hash(displayName, defaultRadiusMeters, distanceUnit, username, usernameRev, dietaryPreferences.join('|'));
}

/// One edit to a profile: only the fields set here are sent, so a save from
/// a phone with an older copy can't overwrite the other settings.
class ProfileChange {
  const ProfileChange({this.displayName, this.dietaryPreferences, this.defaultRadiusMeters, this.distanceUnit});

  final String? displayName;
  final List<String>? dietaryPreferences;
  final int? defaultRadiusMeters;
  final DistanceUnit? distanceUnit;

  /// The columns to update, checked against the table rules; null if a value
  /// breaks a rule or nothing is set.
  Map<String, Object?>? toColumns() {
    final out = <String, Object?>{};
    if (displayName != null) {
      final name = displayName!.trim();
      // runes: characters as Postgres char_length counts them (an emoji is one).
      if (name.isEmpty || name.runes.length > Profile.maxNameLength) return null;
      out['display_name'] = name;
    }
    if (dietaryPreferences != null) {
      if (dietaryPreferences!.any((d) => !Profile.dietaryChoices.contains(d))) return null;
      out['dietary_preferences'] = [for (final d in Profile.dietaryChoices) if (dietaryPreferences!.contains(d)) d];
    }
    if (defaultRadiusMeters != null) {
      if (defaultRadiusMeters! < 500 || defaultRadiusMeters! > maxRadiusMeters) return null;
      out['default_radius_m'] = defaultRadiusMeters;
    }
    if (distanceUnit != null) out['distance_unit'] = distanceUnit!.column;
    return out.isEmpty ? null : out;
  }
}

enum ProfileSaveOutcome { ok, invalid, network, failed }

/// A plain sentence for each save outcome.
String profileSaveMessage(ProfileSaveOutcome outcome) => switch (outcome) {
      ProfileSaveOutcome.ok => 'Saved.',
      ProfileSaveOutcome.invalid => 'Names need 1 to 60 characters.',
      ProfileSaveOutcome.network => 'Couldn’t confirm the save: no connection. Showing your settings as last saved.',
      ProfileSaveOutcome.failed => 'Couldn’t save right now. Your old setting is kept.',
    };

/// Reads and writes the signed-in person's own profile. Screens go through the
/// session, never Supabase directly, so tests can swap in a fake.
abstract class ProfileService {
  /// The profile of [userId], or null if it can't be read.
  Future<Profile?> load(String userId);

  /// Saves [change] to [userId]'s row and returns the whole row as stored
  /// (null unless ok). RLS lets a person update only their own row, so if
  /// another account is signed in by then nothing is written.
  Future<(ProfileSaveOutcome, Profile?)> save(String userId, ProfileChange change);
}

class SupabaseProfileService implements ProfileService {
  SupabaseProfileService(this._client);
  final SupabaseClient _client;

  // home_city stays in the table but the app no longer reads or writes it
  // (TASK-013: nothing used it; saved addresses do that job).
  static const _columns = 'display_name, dietary_preferences, default_radius_m, distance_unit, username, username_rev';

  /// A profile from a table row, or null if the row is unusable.
  static Profile? _fromRow(Map<String, dynamic>? row) {
    if (row == null) return null;
    final name = row['display_name'];
    final diet = row['dietary_preferences'];
    final radius = row['default_radius_m'];
    if (name is! String) return null;
    return Profile(
      displayName: name,
      // Keep only choices this app knows.
      dietaryPreferences: diet is List ? [for (final d in diet) if (d is String && Profile.dietaryChoices.contains(d)) d] : const [],
      defaultRadiusMeters: radius is int ? radius : Profile.defaultRadius,
      distanceUnit: DistanceUnit.fromColumn(row['distance_unit']),
      username: row['username'] is String ? row['username'] as String : null,
      usernameRev: row['username_rev'] is int ? row['username_rev'] as int : 0,
    );
  }

  @override
  Future<Profile?> load(String userId) async {
    try {
      return _fromRow(await _client.from('profiles').select(_columns).eq('id', userId).maybeSingle());
    } catch (_) {
      return null;
    }
  }

  @override
  Future<(ProfileSaveOutcome, Profile?)> save(String userId, ProfileChange change) async {
    final columns = change.toColumns();
    if (columns == null) return (ProfileSaveOutcome.invalid, null);
    try {
      // Only the edited columns (the table grants update on just these).
      final rows = await _client.from('profiles').update(columns).eq('id', userId).select(_columns);
      // No row back: not this person's row (RLS) or it no longer exists.
      final stored = rows.isEmpty ? null : _fromRow(rows.first);
      return stored == null ? (ProfileSaveOutcome.failed, null) : (ProfileSaveOutcome.ok, stored);
    } on SocketException {
      return (ProfileSaveOutcome.network, null);
    } on TimeoutException {
      return (ProfileSaveOutcome.network, null);
    } on ClientException {
      return (ProfileSaveOutcome.network, null);
    } catch (_) {
      return (ProfileSaveOutcome.failed, null);
    }
  }
}
