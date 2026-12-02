// Friends (TASK-015 F1). Fictional data only. The access rules themselves
// are tested in supabase/tests/database/friends.test.sql.
import 'dart:async';

import 'package:cravera/core/session.dart';
import 'package:cravera/main.dart';
import 'package:cravera/screens/friends_screen.dart';
import 'package:cravera/services/craving_search.dart';
import 'package:cravera/services/friends_service.dart';
import 'package:cravera/services/profile_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'auth_test.dart' show FakeAuth;
import 'craving_search_test.dart' show FakePlaces;
import 'profile_test.dart' show FakeProfiles;

class FakeFriends implements FriendsService {
  List<FriendEntry>? entries = [];
  final calls = <String>[];
  FriendOutcome answer = FriendOutcome.sent;
  FriendOutcome usernameAnswer = FriendOutcome.ok;
  Completer<void>? gate;
  Completer<void>? listGate;
  FriendOutcome respondAnswer = FriendOutcome.accepted;
  Completer<void>? respondGate;

  @override
  Future<List<FriendEntry>?> list() async {
    calls.add('list');
    await listGate?.future;
    return entries == null ? null : List.of(entries!);
  }

  @override
  Future<FriendOutcome> setUsername(String? username, {required int revision}) async {
    calls.add('username $username rev $revision');
    await gate?.future;
    return usernameAnswer;
  }

  @override
  Future<FriendOutcome> send(String username) async {
    calls.add('send $username');
    return answer;
  }

  @override
  Future<FriendOutcome> respond(String id, {required bool accept}) async {
    calls.add('${accept ? 'accept' : 'decline'} $id');
    await respondGate?.future;
    return accept ? respondAnswer : FriendOutcome.declined;
  }

  @override
  Future<FriendOutcome> remove(String id) async {
    calls.add('remove $id');
    return FriendOutcome.removed;
  }

  @override
  Future<FriendOutcome> cancel(String id) async {
    calls.add('cancel $id');
    return FriendOutcome.removed;
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Opens the app on Friends, signed in (unless [guest]).
Future<AppSession> _openFriends(
  WidgetTester tester, {
  FakeFriends? friends,
  FakeProfiles? profiles,
  bool guest = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(412, 915);
  addTearDown(tester.view.reset);
  final session = AppSession(
    search: CravingSearch(places: FakePlaces((_) => [])),
    auth: FakeAuth(),
    profiles: profiles ?? FakeProfiles(),
    friends: friends ?? FakeFriends(),
  );
  await tester.pumpWidget(MyApp(session: session));
  await tester.pump();
  if (guest) {
    await tester.tap(find.text('Continue as guest'));
  } else {
    await tester.enterText(find.widgetWithText(TextField, 'Email'), FakeAuth.knownEmail);
    await tester.enterText(find.widgetWithText(TextField, 'Password'), FakeAuth.knownPassword);
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
  }
  await _settle(tester);
  await tester.tap(find.text('Friends'));
  await _settle(tester);
  return session;
}

/// A profile that already has [username].
FakeProfiles _withUsername(String username) {
  final profiles = FakeProfiles();
  profiles.rows['fake-user-${FakeAuth.knownEmail}'] = Profile(displayName: 'Test Diner', username: username);
  return profiles;
}

void main() {
  testWidgets('a guest is asked to create an account, and can invite', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final friends = FakeFriends();
    await _openFriends(tester, friends: friends, guest: true);

    expect(find.textContaining('Create an account to add friends'), findsOneWidget);
    expect(find.text('Create account'), findsOneWidget);
    expect(find.text('Add a friend'), findsNothing);
    expect(find.textContaining('coming'), findsNothing);
    expect(friends.calls, isEmpty, reason: 'a guest never reaches the friends service');

    // Invite opens the share sheet with the invite text.
    final shared = <String>[];
    final realShare = FriendsScreen.shareText;
    addTearDown(() => FriendsScreen.shareText = realShare);
    FriendsScreen.shareText = (text) async => shared.add(text);
    await tester.tap(find.text('Invite a friend'));
    await tester.pump();
    expect(shared, [FriendsScreen.inviteText]);
    expect(copied, isNull, reason: 'nothing copied when sharing works');

    // If sharing fails, the invite is copied instead and the guest is told.
    FriendsScreen.shareText = (_) async => throw Exception('no share sheet');
    await tester.tap(find.text('Invite a friend'));
    await tester.pump();
    expect(copied, FriendsScreen.inviteText);
    expect(find.textContaining('Invite copied'), findsOneWidget);
  });

  testWidgets('without a username, Friends asks for one first', (tester) async {
    final friends = FakeFriends();
    final session = await _openFriends(tester, friends: friends);

    expect(find.text('Pick a username so friends can add you'), findsOneWidget);
    expect(find.text('Add a friend'), findsNothing, reason: 'no requests before a username');

    await tester.tap(find.text('Pick a username'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'no');
    await tester.pump();
    expect(find.text('3 to 20 letters, numbers or _'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Username'), ' Test_Diner ');
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await _settle(tester);

    expect(friends.calls, contains('username test_diner rev 0'), reason: 'sent trimmed and lowercase');
    expect(session.profile?.username, 'test_diner');
    expect(find.text('You’re @test_diner'), findsOneWidget);
    expect(find.text('Add a friend'), findsOneWidget);
  });

  testWidgets('the picker stays closed while a username save is on its way', (tester) async {
    final friends = FakeFriends()..gate = Completer<void>();
    final session = await _openFriends(tester, friends: friends);
    await tester.tap(find.text('Pick a username'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'test_diner');
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await _settle(tester);
    expect(session.profileSaving, isTrue);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Pick a username')).onPressed, isNull,
        reason: 'a second editor would be based on a value about to change');
    friends.gate!.complete();
    await _settle(tester);
    expect(session.profile?.username, 'test_diner');
  });

  test('a username save uses the revision its editor opened with', () async {
    final friends = FakeFriends();
    final session = AppSession(
      search: CravingSearch(places: FakePlaces((_) => [])),
      auth: FakeAuth(),
      profiles: FakeProfiles(),
      friends: friends,
    );
    await session.signInWithEmail(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await session.profileReady;
    expect(await session.setUsername('first_name'), FriendOutcome.ok);
    expect(session.profile?.usernameRev, 1);
    // An editor opened before that save still sends revision 0, so the
    // server can refuse it instead of overwriting first_name.
    await session.setUsername('second_name', revision: 0);
    expect(friends.calls.last, 'username second_name rev 0');
  });

  testWidgets('a taken username is not shown as yours', (tester) async {
    final friends = FakeFriends()..usernameAnswer = FriendOutcome.taken;
    final session = await _openFriends(tester, friends: friends);
    await tester.tap(find.text('Pick a username'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'someone_else');
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await _settle(tester);
    expect(session.profile?.username, isNull);
    expect(find.text(friendMessage(FriendOutcome.taken)), findsOneWidget);
  });

  testWidgets('requests, friends and sent requests, each with its own actions', (tester) async {
    final friends = FakeFriends()
      ..entries = [
        const FriendEntry(id: 'f-in', kind: FriendKind.incoming, username: 'fake_asker', displayName: 'Fake Asker'),
        const FriendEntry(id: 'f-pal', kind: FriendKind.friend, username: 'fake_pal', displayName: 'Fake Pal'),
        const FriendEntry(id: 'f-out', kind: FriendKind.outgoing, username: 'fake_waiting'),
      ];
    await _openFriends(tester, friends: friends, profiles: _withUsername('test_diner'));

    expect(find.text('Fake Asker'), findsOneWidget);
    expect(find.text('Fake Pal'), findsOneWidget);
    expect(find.text('@fake_waiting'), findsOneWidget);
    expect(find.text('Waiting for them'), findsOneWidget);

    await tester.tap(find.text('Accept'));
    await _settle(tester);
    expect(friends.calls, contains('accept f-in'));
    expect(find.text(friendMessage(FriendOutcome.accepted)), findsOneWidget);

    // Removing a friend asks first; Cancel removes nothing.
    await tester.ensureVisible(find.byTooltip('Remove Fake Pal'));
    await tester.tap(find.byTooltip('Remove Fake Pal'));
    await _settle(tester);
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TextButton, 'Cancel')));
    await _settle(tester);
    expect(friends.calls.where((c) => c.startsWith('remove')), isEmpty);
    await tester.tap(find.byTooltip('Remove Fake Pal'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, 'Remove'));
    await _settle(tester);
    expect(friends.calls, contains('remove f-pal'));

    await tester.ensureVisible(find.text('Waiting for them'));
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await _settle(tester);
    expect(friends.calls, contains('cancel f-out'), reason: 'Cancel only cancels a pending request, never a friendship');
  });

  testWidgets('a request answered elsewhere says so, and buttons wait for the new list', (tester) async {
    final friends = FakeFriends()
      ..entries = [const FriendEntry(id: 'f-in', kind: FriendKind.incoming, username: 'fake_asker', displayName: 'Fake Asker')]
      ..respondAnswer = FriendOutcome.gone;
    await _openFriends(tester, friends: friends, profiles: _withUsername('test_diner'));
    friends.listGate = Completer<void>();
    await tester.tap(find.text('Accept'));
    await tester.pump();
    expect(find.text(friendMessage(FriendOutcome.gone)), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Accept')).onPressed, isNull,
        reason: 'no second tap while the list is read again');
    friends.entries = [];
    friends.listGate!.complete();
    await _settle(tester);
    expect(find.text('Accept'), findsNothing);
    expect(friends.calls.where((c) => c.startsWith('accept')), hasLength(1));
  });

  test('a username change sends what this phone last saw, and a "changed" answer reloads it', () async {
    final profiles = _withUsername('test_diner');
    final friends = FakeFriends()..usernameAnswer = FriendOutcome.changed;
    final session = AppSession(
      search: CravingSearch(places: FakePlaces((_) => [])),
      auth: FakeAuth(),
      profiles: profiles,
      friends: friends,
    );
    await session.signInWithEmail(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await session.profileReady;
    // Changed on another phone meanwhile.
    profiles.rows['fake-user-${FakeAuth.knownEmail}'] =
        const Profile(displayName: 'Test Diner', username: 'other_phone', usernameRev: 4);
    expect(await session.setUsername('new_name'), FriendOutcome.changed);
    expect(friends.calls, contains('username new_name rev 0'));
    expect(session.profile?.username, 'other_phone', reason: 'shows what is stored now');
    expect(session.profile?.usernameRev, 4, reason: 'the next change is based on it');

    // If what is stored can't be read, the answer doesn't claim to show it.
    profiles.loadFails = true;
    expect(await session.setUsername('newer_name'), FriendOutcome.network);
    expect(session.profile?.username, 'other_phone');
  });

  testWidgets('an answer that arrives after signing out is not shown', (tester) async {
    final friends = FakeFriends()
      ..entries = [const FriendEntry(id: 'f-in', kind: FriendKind.incoming, username: 'fake_asker', displayName: 'Fake Asker')]
      ..respondGate = Completer<void>();
    final session = await _openFriends(tester, friends: friends, profiles: _withUsername('test_diner'));
    await tester.tap(find.text('Accept'));
    await tester.pump();
    session.signOut();
    friends.respondGate!.complete();
    await _settle(tester);
    expect(find.text(friendMessage(FriendOutcome.accepted)), findsNothing);
  });

  testWidgets('Add a friend sends the exact username, and only a valid one', (tester) async {
    final friends = FakeFriends();
    await _openFriends(tester, friends: friends, profiles: _withUsername('test_diner'));
    expect(find.text('No friends yet. Add someone by their username, or invite them.'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Add a friend'), 'a b');
    await tester.tap(find.text('Send request'));
    await _settle(tester);
    expect(friends.calls.where((c) => c.startsWith('send')), isEmpty, reason: 'an impossible username is not sent');
    expect(find.text(friendMessage(FriendOutcome.invalid)), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Add a friend'), ' Fake_Pal ');
    await tester.tap(find.text('Send request'));
    await _settle(tester);
    expect(friends.calls, contains('send fake_pal'));
    expect(find.text(friendMessage(FriendOutcome.sent)), findsOneWidget);
    expect(find.text(' Fake_Pal '), findsNothing, reason: 'cleared once sent');

    friends.answer = FriendOutcome.notFound;
    await tester.enterText(find.widgetWithText(TextField, 'Add a friend'), 'fake_nobody');
    await tester.tap(find.text('Send request'));
    await _settle(tester);
    expect(find.text(friendMessage(FriendOutcome.notFound)), findsOneWidget);
    expect(find.text('fake_nobody'), findsOneWidget, reason: 'kept, to fix a typo');
  });

  testWidgets('a list that cannot be read says so, and Try again reads it again', (tester) async {
    final friends = FakeFriends()..entries = null;
    await _openFriends(tester, friends: friends, profiles: _withUsername('test_diner'));
    expect(find.text('Couldn’t load your friends.'), findsOneWidget);
    friends.entries = [const FriendEntry(id: 'f-pal', kind: FriendKind.friend, username: 'fake_pal', displayName: 'Fake Pal')];
    await tester.tap(find.text('Try again'));
    await _settle(tester);
    expect(find.text('Fake Pal'), findsOneWidget);
    expect(find.text('Couldn’t load your friends.'), findsNothing);
  });

  test('a username answer for an account that signed out meanwhile is dropped', () async {
    final auth = FakeAuth();
    final friends = FakeFriends()..gate = Completer<void>();
    final session = AppSession(
      search: CravingSearch(places: FakePlaces((_) => [])),
      auth: auth,
      profiles: FakeProfiles(),
      friends: friends,
    );
    await session.signInWithEmail(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await session.profileReady;
    expect(session.profile, isNotNull);

    expect(await session.setUsername('no'), FriendOutcome.invalid);
    expect(friends.calls.where((c) => c.startsWith('username')), isEmpty, reason: 'checked before sending');

    final pending = session.setUsername('test_diner');
    await Future<void>.delayed(Duration.zero);
    session.signOut();
    friends.gate!.complete();
    expect(await pending, FriendOutcome.failed);
    expect(session.profile, isNull);
  });

  test('list rows the app cannot use are skipped', () {
    expect(FriendEntry.fromRow({'id': 'x', 'kind': 'stranger'}), isNull);
    expect(FriendEntry.fromRow({'kind': 'friend'}), isNull);
    final outgoing = FriendEntry.fromRow({'id': 'x', 'kind': 'outgoing', 'username': 'fake_pal', 'display_name': null})!;
    expect(outgoing.title, '@fake_pal');
    expect(usernameFormat.hasMatch(normalizeUsername(' Fake_Pal ')), isTrue);
    expect(usernameFormat.hasMatch('fake-pal'), isFalse);
  });
}
