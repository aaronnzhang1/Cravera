import 'dart:async';

import 'package:flutter/widgets.dart';

import 'units.dart' show chosenUnit;
import '../models/restaurant.dart';
import '../services/auth_service.dart';
import '../services/profile_service.dart';
import '../services/craving_search.dart';
import '../services/friends_service.dart';
import '../services/location_service.dart';
import '../services/places_service.dart' show PlaceSuggestion, PlacesService;
import '../services/saved_addresses_service.dart';
import '../services/saved_hub.dart';
import '../services/saved_places_service.dart';

class AppSession extends ChangeNotifier {
  AppSession({
    this.locationService = const LocationService(),
    CravingSearch? search,
    this.auth,
    this.profiles,
    this.addresses,
    this.friends,
    SavedHub? saved,
  })
      : search = search ?? CravingSearch(),
        saved = saved ?? SavedHub() {
    // Screens listen to the session, so pass search and Saved changes on.
    this.search.addListener(notifyListeners);
    this.saved.addListener(notifyListeners);
    // Follow sign-in changes from the server too (a stored session that
    // expires, or one restored when the app starts).
    _authChanges = auth?.signedInChanges.listen((_) => _syncAccount());
    _syncAccount(notify: false);
  }

  /// The account this session is showing; null for guests and signed out.
  /// Tracked on its own (not through the display name, which loads later),
  /// so losing or replacing an account always clears its local data.
  String? _accountId;

  /// Numbers display-name lookups: an answer for an older session is dropped.
  int _nameRequest = 0;

  /// Goes up whenever an account is lost or replaced on this device, so
  /// screens can drop anything the previous person typed or opened.
  int _accountGeneration = 0;
  int get accountGeneration => _accountGeneration;

  /// The signed-in account's ID (null for guests). Screens capture it before
  /// an account action, so the action can't land on a different account.
  String? get accountId => _accountId;

  /// Matches [_accountId] to the auth service: clears the previous account's
  /// data on this device when it was lost or replaced, then loads the new
  /// account's display name.
  void _syncAccount({bool notify = true}) {
    final service = auth;
    final id = (service != null && service.isSignedIn) ? service.userId : null;
    if (id == _accountId) return;
    final hadAccount = _accountId != null;
    _accountId = id;
    _nameRequest++;
    if (hadAccount) {
      _accountGeneration++;
      _clearUserData();
    }
    if (id != null) {
      _isGuest = false;
      unawaited(_loadDisplayName(id, _nameRequest));
      unawaited(_loadAddresses());
    }
    // Saved follows the account: the previous person's places are cleared.
    saved.switchAccount(id);
    if (notify) notifyListeners();
  }

  /// Accounts (TASK-003). Null when the app has no Supabase key: then only
  /// guest mode works. Tests pass a fake.
  final AuthService? auth;
  StreamSubscription<bool>? _authChanges;

  @override
  void dispose() {
    _authChanges?.cancel();
    super.dispose();
  }

  /// The signed-in person's settings (TASK-UI-3). Null when the app has no
  /// Supabase key. Tests pass a fake.
  final ProfileService? profiles;

  /// The signed-in person's profile, once loaded; null for guests.
  Profile? _profileValue;
  Profile? get profile => _profileValue;
  Profile? get _profile => _profileValue;

  /// Every change of profile also sets the unit the whole app shows
  /// distances in (TASK-010): theirs, or the phone's region without one.
  set _profile(Profile? p) {
    _profileValue = p;
    chosenUnit = p?.distanceUnit;
  }

  /// True when the profile couldn't be loaded; [retryProfileLoad] tries again.
  bool _profileLoadFailed = false;
  bool get profileLoadFailed => _profileLoadFailed;

  /// Completes when the signed-in person's profile has loaded (or failed), so
  /// a search right after sign-in uses their saved distance.
  /// Waits at most [profileWait]: a stalled load never blocks search (it
  /// then uses the server's default distance).
  Future<void> get profileReady =>
      (_profileLoad ?? Future.value()).timeout(profileWait, onTimeout: () {});
  static const profileWait = Duration(seconds: 5);
  Future<void>? _profileLoad;

  /// Loads the signed-in person's profile (or just the display name without a
  /// profile service); dropped if the account changed or signed out meanwhile.
  Future<void> _loadDisplayName(String accountId, int request) {
    return _profileLoad = () async {
      // Bounded: a read that never answers shows "Try again", not "Loading…".
      final loaded = await profiles?.load(accountId).timeout(profileWait, onTimeout: () => null);
      final name = loaded?.displayName ?? await auth?.displayName().timeout(profileWait, onTimeout: () => null);
      if (request != _nameRequest || _accountId != accountId) return;
      _profile = loaded;
      _profileLoadFailed = profiles != null && loaded == null;
      search.radiusMeters = loaded?.defaultRadiusMeters;
      _displayName = name ?? auth?.email?.split('@').first ?? 'there';
      notifyListeners();
    }();
  }

  /// Tries loading the profile again after a failure.
  Future<void> retryProfileLoad() async {
    final account = _accountId;
    if (account == null || !_profileLoadFailed) return;
    _profileLoadFailed = false;
    notifyListeners();
    await _loadDisplayName(account, ++_nameRequest);
  }

  /// Saves one edit to the signed-in person's profile. Only the edited field
  /// is sent, and the stored row the server returns replaces the copy here.
  /// Bound to the account signed in when it was called: if that changes
  /// before the answer, the answer is dropped (and RLS stops a write to
  /// another person's row).
  Future<ProfileSaveOutcome> updateProfile(ProfileChange change) async {
    final service = profiles;
    final account = _accountId;
    if (service == null || account == null || _profile == null) return ProfileSaveOutcome.failed;
    if (change.toColumns() == null) return ProfileSaveOutcome.invalid;
    final generation = _accountGeneration;
    return _inSaveQueue(account, generation, ProfileSaveOutcome.failed, () => _save(service, account, generation, change));
  }

  /// Friends (TASK-015). Null when the app has no Supabase key. Tests pass a fake.
  final FriendsService? friends;

  /// Sets the signed-in person's username, or clears it with null or blank.
  /// Queued with profile saves and bound to the account, like [updateProfile].
  /// [revision] is the one the editor opened with: if another save changed
  /// it meanwhile, the server refuses rather than overwrite that save.
  Future<FriendOutcome> setUsername(String? text, {int? revision}) async {
    final service = friends;
    final profileService = profiles;
    final account = _accountId;
    if (service == null || profileService == null || account == null || _profile == null) return FriendOutcome.failed;
    final name = normalizeUsername(text ?? '');
    final value = name.isEmpty ? null : name;
    if (value != null && !usernameFormat.hasMatch(value)) return FriendOutcome.invalid;
    final generation = _accountGeneration;
    return _inSaveQueue(account, generation, FriendOutcome.failed, () async {
      // The revision this phone last read: the server writes only if it
      // still holds, so a write that arrives late can't undo a later one.
      final outcome = await service
          .setUsername(value, revision: revision ?? _profile?.usernameRev ?? 0)
          .timeout(profileWait * 2, onTimeout: () => FriendOutcome.network);
      if (_accountId != account || _accountGeneration != generation) return FriendOutcome.failed;
      if (outcome == FriendOutcome.ok) {
        _profile = _profile?.withUsername(value);
        notifyListeners();
      } else if (outcome == FriendOutcome.network || outcome == FriendOutcome.changed) {
        final reloaded = await _reloadAfterLostAnswer(profileService, account, generation);
        // "Showing what's saved now" only when it is.
        if (!reloaded) return FriendOutcome.network;
      }
      return outcome;
    });
  }

  /// Runs [run] after the saves before it, in the order they were made: a
  /// quick second edit can't be overwritten by the first one arriving late,
  /// and an older answer can't replace a newer one on screen. Answers
  /// [onAccountChange] without running if the account changed meanwhile.
  Future<T> _inSaveQueue<T>(String account, int generation, T onAccountChange, Future<T> Function() run) async {
    final before = _saving;
    final done = Completer<void>();
    _saving = done.future;
    _savesInFlight++;
    notifyListeners();
    try {
      await before;
      if (_accountId != account || _accountGeneration != generation) return onAccountChange;
      return await run();
    } finally {
      done.complete();
      // An account change reset the counter; an old save can't touch it.
      if (_accountGeneration == generation) {
        _savesInFlight--;
        notifyListeners();
      }
    }
  }

  /// The save in flight, if any; the next one waits for it.
  Future<void> _saving = Future.value();

  /// True while a profile save is on its way. Editors are closed meanwhile,
  /// so an edit can't start from a value that is about to change.
  bool get profileSaving => _savesInFlight > 0;
  int _savesInFlight = 0;

  Future<ProfileSaveOutcome> _save(ProfileService service, String account, int generation, ProfileChange change) async {
    // Bounded: a save that never answers counts as a lost answer (then the
    // stored row is read back), so the editors can't stay locked.
    final (outcome, stored) = await service
        .save(account, change)
        .timeout(profileWait * 2, onTimeout: () => (ProfileSaveOutcome.network, null));
    if (_accountId != account || _accountGeneration != generation) return ProfileSaveOutcome.failed;
    if (outcome == ProfileSaveOutcome.network) {
      await _reloadAfterLostAnswer(service, account, generation);
      return ProfileSaveOutcome.network;
    }
    if (outcome != ProfileSaveOutcome.ok || stored == null) return outcome == ProfileSaveOutcome.ok ? ProfileSaveOutcome.failed : outcome;
    _profile = stored;
    _displayName = stored.displayName;
    search.radiusMeters = stored.defaultRadiusMeters;
    notifyListeners();
    return ProfileSaveOutcome.ok;
  }

  /// The answer to a save was lost, but the row may have been saved: show
  /// what is stored now (settings and search distance), if it can be read.
  /// Bounded: a read that never answers mustn't keep the editors locked.
  /// True if it was read and shown.
  Future<bool> _reloadAfterLostAnswer(ProfileService service, String account, int generation) async {
    final now = await service.load(account).timeout(profileWait * 2, onTimeout: () => null);
    if (now == null || _accountId != account || _accountGeneration != generation) return false;
    _profile = now;
    _displayName = now.displayName;
    search.radiusMeters = now.defaultRadiusMeters;
    notifyListeners();
    return true;
  }

  /// Finds where to search. Tests pass a fake.
  final LocationService locationService;

  /// The current craving search and its results. Tests pass one with a fake
  /// [PlacesService].
  final CravingSearch search;

  /// The signed-in person's saved places (TASK-004). Tests pass a fake service.
  final SavedHub saved;

  String? _displayName;
  SearchLocation? _searchLocation;
  LocationProblem? _locationProblem;
  bool _locating = false;

  /// Numbers each location request. Only the newest may write its result:
  /// an older GPS or typed lookup that finishes late is dropped, so it can't
  /// replace the user's newer choice, or hand a signed-out user's location
  /// to the next one. Sign out also bumps it.
  int _locationRequest = 0;
  bool _isGuest = false;

  /// Signed in to a real account (a session exists on this device).
  bool get isSignedIn => auth?.isSignedIn ?? false;

  /// The signed-in person's email, for Profile.
  String? get email => auth?.email;

  /// True when the user chose "Continue as guest": they can use the app but have no account.
  bool get isGuest => _isGuest && !isSignedIn;

  /// Whether the user may enter the app screens (signed in or browsing as a guest).
  bool get canEnterApp => isSignedIn || isGuest;
  String get displayName => (_displayName ?? '').trim().isEmpty ? 'there' : _displayName!.trim();


  /// Where searches happen: the device location or a typed place. Null until found.
  SearchLocation? get searchLocation => _searchLocation;

  /// Why the device location failed, so the screen can explain it.
  LocationProblem? get locationProblem => _locationProblem;
  bool get isLocating => _locating;

  /// True while the search area may be about to change (device fix or typed
  /// place still being looked up). Searching and directions wait for it, so
  /// nothing runs against the area the user is leaving.
  bool get locationChanging => _locating || _lookingUpPlace;
  bool _lookingUpPlace = false;

  /// Uses the device location. On failure, keeps any typed place already set.
  Future<void> useDeviceLocation() async {
    if (_locating) return;
    final request = ++_locationRequest;
    _locating = true;
    // This replaces any typed lookup still running, whose stale answer won't
    // clear its own flag, so clear it here or search would stay blocked.
    _lookingUpPlace = false;
    notifyListeners();
    final result = await locationService.current();
    if (request != _locationRequest) return; // a newer choice or sign out won
    _locating = false;
    if (result.location != null) {
      _setSearchLocation(result.location!);
      _locationProblem = null;
    } else {
      _locationProblem = result.problem;
    }
    notifyListeners();
  }

  /// Looks up a typed place. Returns false if it could not be found.
  Future<bool> useTypedPlace(String place) async {
    final request = ++_locationRequest;
    // A typed place replaces any device lookup still running.
    if (_locating) {
      _locating = false;
      notifyListeners();
    }
    _lookingUpPlace = true;
    notifyListeners();
    final SearchLocation? found;
    try {
      found = await locationService.lookUp(place);
    } finally {
      // Only the newest lookup clears the flag; sign out clears it too.
      if (request == _locationRequest) _lookingUpPlace = false;
    }
    if (request != _locationRequest) return false; // a newer choice or sign out won
    if (found == null) {
      notifyListeners();
      return false;
    }
    _setSearchLocation(found);
    notifyListeners();
    return true;
  }

  /// Looks up a typed place and sets nothing: the sheet shows the match
  /// first (TASK-UI-5). Null if it wasn't found, or if a newer location
  /// choice, a sign-out or another account came while the phone was looking:
  /// the answer was for someone or something else by then.
  Future<SearchLocation?> findTypedPlace(String place) async {
    final request = _locationRequest;
    final generation = accountGeneration;
    final found = await locationService.lookUp(place);
    return request == _locationRequest && generation == accountGeneration ? found : null;
  }

  /// Whether Google's suggestions can be asked for at all (the app has its
  /// server key). Without them the sheet works as before, with "Find".
  bool get canSuggestPlaces => search.places != null;

  /// Google's suggestions for the place being typed (TASK-009a), or null when
  /// there are none to be had, or the account changed while they were
  /// fetched: what one person typed is never answered to another.
  Future<List<PlaceSuggestion>?> suggestPlaces(String words, String sessionToken) async {
    final service = search.places;
    if (service == null) return null;
    final generation = accountGeneration;
    final found = await service.suggestPlaces(words, sessionToken: sessionToken, near: _searchLocation);
    return generation == accountGeneration ? found : null;
  }

  /// Where a picked suggestion is, and sets nothing: like [findTypedPlace],
  /// the sheet shows the match first. Null if it couldn't be looked up, or if
  /// a newer location choice, a sign-out or another account came meanwhile.
  Future<SearchLocation?> findSuggestedPlace(PlaceSuggestion picked, String sessionToken) async {
    final service = search.places;
    if (service == null) return null;
    final request = _locationRequest;
    final generation = accountGeneration;
    final spot = await service.resolveSuggestion(picked.placeId, sessionToken: sessionToken);
    if (spot == null || request != _locationRequest || generation != accountGeneration) return null;
    return SearchLocation(
      latitude: spot.latitude,
      longitude: spot.longitude,
      label: picked.title,
      matchedAddress: spot.address ?? [picked.title, ?picked.subtitle].join(', '),
      matchedByGoogle: true,
      placeId: picked.placeId,
    );
  }

  /// Saved addresses (TASK-009b): signed-in people only. Null when the app
  /// has no Supabase key; tests pass a fake.
  final SavedAddressesService? addresses;
  List<SavedAddress> _addresses = const [];

  /// The signed-in person's saved places to search from: Home and Work
  /// first, then the rest in the order saved. Empty for guests.
  List<SavedAddress> get savedAddresses => _addresses;

  void _setAddresses(List<SavedAddress> list) {
    int rank(SavedAddress a) => a.kind.index;
    _addresses = [...list]..sort((a, b) => rank(a).compareTo(rank(b)));
  }

  /// Counts saves and removals, at their start and their end. A list read
  /// that overlaps one may be older than it, so it is asked again instead.
  int _addressWrites = 0;

  bool _addressesFailed = false;

  /// The last read of the saved places failed, so the list shown may be
  /// missing some: Profile offers to read it again (not "None yet").
  bool get addressesLoadFailed => _addressesFailed;

  /// Reads the saved places again (Profile's "try again").
  Future<void> reloadAddresses() => _loadAddresses();

  Future<void> _loadAddresses() async {
    final service = addresses;
    if (service == null || _accountId == null) return;
    final generation = accountGeneration;
    final writes = _addressWrites;
    final list = await service.list();
    // The answer belongs to the person it was asked for.
    if (generation != accountGeneration || _accountId == null) return;
    if (list == null) {
      _addressesFailed = true;
      notifyListeners();
      return;
    }
    // A save or removal ran meanwhile: this answer may not have it.
    if (writes != _addressWrites) return _loadAddresses();
    _addressesFailed = false;
    _setAddresses(list);
    notifyListeners();
  }

  /// Saves a place (one Google picked) for the signed-in person.
  Future<AddressOutcome> saveAddress(AddressKind kind, String label, String placeId) async {
    final service = addresses;
    if (service == null || _accountId == null) return AddressOutcome.failed;
    final generation = accountGeneration;
    final started = ++_addressWrites;
    final (outcome, row) = await service.add(kind, label, placeId);
    // Another save or removal ran while this one waited: its answer may be
    // older than that (the row may be gone again), so it is not merged.
    final overlapped = _addressWrites != started;
    _addressWrites++;
    if (generation != accountGeneration) return AddressOutcome.failed;
    if (row != null && !overlapped) {
      // By ID: a list read may already have brought this row.
      _setAddresses([for (final a in _addresses) if (a.id != row.id) a, row]);
    } else if (outcome != AddressOutcome.invalid) {
      // Overlapped, not confirmed, or refused because one is there: the list
      // is read again, so it shows what is stored (and what can be removed).
      unawaited(_loadAddresses());
    }
    notifyListeners();
    return outcome;
  }

  Future<AddressOutcome> removeAddress(String id) async {
    final service = addresses;
    if (service == null || _accountId == null) return AddressOutcome.failed;
    final generation = accountGeneration;
    _addressWrites++;
    final outcome = await service.remove(id);
    _addressWrites++;
    if (generation != accountGeneration) return AddressOutcome.failed;
    if (outcome == AddressOutcome.ok) {
      _setAddresses([for (final a in _addresses) if (a.id != id) a]);
    } else {
      unawaited(_loadAddresses()); // it may have gone through
    }
    notifyListeners();
    return outcome;
  }

  /// Where a saved address is now, from Google (never stored); null if it
  /// couldn't be looked up, or the account or location choice changed meanwhile.
  Future<SearchLocation?> findSavedAddress(SavedAddress address) async {
    final service = search.places;
    if (service == null) return null;
    final request = _locationRequest;
    final generation = accountGeneration;
    final spot = await service.resolveSuggestion(address.placeId, sessionToken: PlacesService.newSessionToken());
    if (spot == null || request != _locationRequest || generation != accountGeneration) return null;
    return SearchLocation(
      latitude: spot.latitude,
      longitude: spot.longitude,
      label: address.label,
      matchedAddress: spot.address,
      matchedByGoogle: true,
      placeId: address.placeId,
    );
  }

  /// Searches around a place [findTypedPlace] returned, once the guest has
  /// confirmed it. It replaces any device or typed lookup still running:
  /// pressing "Search here" is the newest choice, so a device lookup that
  /// started on its own while the sheet was open never undoes it.
  void useFoundPlace(SearchLocation place) {
    ++_locationRequest;
    _locating = false;
    _lookingUpPlace = false;
    _setSearchLocation(place);
    notifyListeners();
  }

  /// Results belong to the area they were searched in: a new area drops the
  /// current search, including one still waiting for an answer.
  void _setSearchLocation(SearchLocation location) {
    final old = _searchLocation;
    _searchLocation = location;
    final moved = old == null || old.latitude != location.latitude || old.longitude != location.longitude;
    if (moved && search.status != SearchStatus.idle) search.reset();
  }

  /// Signs in with email and password. A guest's place and search are kept.
  Future<AuthOutcome> signInWithEmail({required String email, required String password}) async {
    final service = auth;
    if (service == null) return AuthOutcome.failed;
    final outcome = await service.signIn(email: email, password: password);
    if (outcome == AuthOutcome.ok) _syncAccount(notify: false);
    notifyListeners();
    return outcome;
  }

  /// Creates an account. With email confirmation on, the result is
  /// [AuthOutcome.confirmEmail] and nobody is signed in yet.
  Future<AuthOutcome> signUpWithEmail({required String name, required String email, required String password}) async {
    final service = auth;
    if (service == null) return AuthOutcome.failed;
    final outcome = await service.signUp(email: email, password: password, displayName: name);
    if (outcome == AuthOutcome.ok) _syncAccount(notify: false);
    notifyListeners();
    return outcome;
  }

  /// Deletes the signed-in person's own account (server-side), then clears
  /// everything on this device like sign out.
  /// Only for [expectedAccountId], the account the guest confirmed for: if
  /// another account is signed in by now, nothing is deleted or cleared.
  Future<AuthOutcome> deleteAccount({required String expectedAccountId}) async {
    final service = auth;
    if (service == null || _accountId != expectedAccountId) return AuthOutcome.failed;
    final outcome = await service.deleteAccount(expectedUserId: expectedAccountId);
    // The service already signed out the deleted account (and only it). Re-read
    // who is signed in now; that clears the deleted account's local data and
    // never signs out an account that replaced it.
    _syncAccount();
    return outcome;
  }

  void continueAsGuest() {
    _isGuest = true;
    notifyListeners();
  }

  void signOut() {
    final service = auth;
    if (service != null && service.isSignedIn) unawaited(service.signOut());
    if (_accountId != null) _accountGeneration++;
    _accountId = null;
    _nameRequest++;
    _clearUserData();
    notifyListeners();
  }

  /// Forgets everything about the person on this device (sign out, account
  /// deleted, or the session expired).
  void _clearUserData() {
    _displayName = null;
    _addresses = const [];
    _addressesFailed = false;
    _profile = null;
    _profileLoadFailed = false;
    // A save from the previous person neither delays nor locks the next one's.
    _saving = Future.value();
    _savesInFlight = 0;
    _profileLoad = null;
    search.radiusMeters = null;
    _isGuest = false;
    _searchLocation = null;
    _locationProblem = null;
    _locating = false;
    _lookingUpPlace = false;
    _locationRequest++;
    search.reset(); // the next user must not see this search
    saved.switchAccount(null); // the next person on this phone must not see these
    notifyListeners();
  }

  /// Whether the signed-in person has saved [placeId].
  bool isBookmarked(String placeId) => isSignedIn && saved.contains(placeId);

  /// The signed-in person's stored row for [placeId], if saved.
  SavedPlace? savedRow(String placeId) => isSignedIn ? saved.items.where((p) => p.placeId == placeId).firstOrNull : null;

  /// Saves or unsaves [restaurant] for the signed-in person. Null for guests:
  /// nothing is saved on the device as if it were (the screen asks them to
  /// create an account). [shownRow] is the row the bookmark was drawn with
  /// (null: drawn as not saved): the tap does what the button showed, never
  /// the opposite after a list read, and removes only that row.
  Future<SavedOutcome?> toggleBookmark(Restaurant restaurant, {SavedPlace? shownRow, bool? shownSaved}) async {
    if (!isSignedIn) return null;
    final remove = shownSaved ?? saved.contains(restaurant.placeId);
    return remove ? saved.remove(restaurant.placeId, expected: shownRow) : saved.add(restaurant.placeId);
  }
}

class AppSessionScope extends InheritedNotifier<AppSession> {
  const AppSessionScope({
    super.key,
    required AppSession session,
    required super.child,
  }) : super(notifier: session);

  static AppSession of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppSessionScope>();
    assert(scope != null, 'AppSessionScope not found in widget tree');
    return scope!.notifier!;
  }
}
