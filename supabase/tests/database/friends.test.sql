-- Denial-path tests for usernames and friendships (TASK-015 F1). Run: supabase test db
-- (needs the local stack: supabase start). Fictional users only.
begin;
select plan(74);

-- A, B and C have accounts; D has one but no username yet.
insert into auth.users (id, email, raw_user_meta_data)
values
  ('11111111-1111-4111-8111-111111111111', 'tester-a@example.test', '{"display_name": "Tester A"}'),
  ('22222222-2222-4222-8222-222222222222', 'tester-b@example.test', '{"display_name": "Tester B"}'),
  ('33333333-3333-4333-8333-333333333333', 'tester-c@example.test', '{"display_name": "Tester C"}'),
  ('44444444-4444-4444-8444-444444444444', 'tester-d@example.test', '{"display_name": "Tester D"}');

-- B and C pick usernames (as the owner, so the tests below start with a clean limit).
update public.profiles set username = 'tester_b' where id = '22222222-2222-4222-8222-222222222222';
update public.profiles set username = 'tester_c' where id = '33333333-3333-4333-8333-333333333333';

-- Runs the rest as [who] (a signed-in person).
create function pg_temp.sign_in(who uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', who, 'role', 'authenticated')::text, true);
$$;

-- ── Usernames ──────────────────────────────────────────────────────────────
set local role authenticated;
select pg_temp.sign_in('11111111-1111-4111-8111-111111111111');

select is(public.send_friend_request('tester_b'), 'need_username', 'no request before picking a username');
select is(public.set_username('ab', 0), 'invalid', 'a username needs at least 3 characters');
select is(public.set_username('bad name', 0), 'invalid', 'only a-z, 0-9 and _');
select is(public.set_username(repeat('a', 21), 0), 'invalid', 'at most 20 characters');
select is(public.set_username('tester_b', 0), 'taken', 'a username someone has is taken');
select is(public.set_username('  Tester_A  ', 0), 'ok', 'a free username is set');
select is((select (username, username_rev)::text from public.profiles), '(tester_a,1)',
  'stored trimmed and lowercase, revision 1');
select is(public.set_username('tester_x', 0), 'changed', 'a write based on an old revision changes nothing');
select is(public.set_username('tester_a2', 1), 'ok', 'changed away');
select is(public.set_username('tester_a', 2), 'ok', 'and back');
select is(public.set_username('tester_x', 1), 'changed', 'a late write cannot undo a change away and back');
select is((select username from public.profiles), 'tester_a', 'still tester_a');
select throws_ok($$update public.profiles set username = 'sneaky' where id = '11111111-1111-4111-8111-111111111111'$$,
  '42501', null, 'a username cannot be written directly (no column grant)');
select throws_ok($$update public.profiles set username_rev = 0 where id = '11111111-1111-4111-8111-111111111111'$$,
  '42501', null, 'nor its revision');
select is((select count(*)::int from public.profiles), 1, 'A still reads only their own profile');

-- ── Requests ───────────────────────────────────────────────────────────────
select is(public.send_friend_request('tester'), 'not_found', 'a partial username finds nobody');
select is(public.send_friend_request('tester_'), 'not_found', 'a prefix finds nobody');
select is(public.send_friend_request('tester_a'), 'self', 'no request to yourself');
select is(public.send_friend_request(' TESTER_B '), 'sent', 'A asks B by exact username, any case');
select is(public.send_friend_request('tester_b'), 'already', 'not twice');
select throws_ok($$select * from public.friendships$$, '42501', null, 'no direct read, even of your own rows (no account IDs)');
select throws_ok($$insert into public.friendships (requester, addressee, requested_as)
  values ('11111111-1111-4111-8111-111111111111', '33333333-3333-4333-8333-333333333333', 'tester_c')$$,
  '42501', null, 'no direct insert');
select throws_ok($$update public.friendships set status = 'accepted'$$, '42501', null, 'no direct update');
select throws_ok($$delete from public.friendships$$, '42501', null, 'no direct delete');

-- The request's ID, as a client would have it from list_friends.
reset role;
create temp table ab as select id from public.friendships;
grant select on ab to authenticated;
set local role authenticated;
select pg_temp.sign_in('11111111-1111-4111-8111-111111111111');

select is((select id from public.list_friends()), (select id from ab), 'A lists the request');
select is((select kind from public.list_friends()), 'outgoing', 'as outgoing');
select is((select username from public.list_friends()), 'tester_b', 'with the username A typed');
select is((select display_name from public.list_friends()), null, 'and not B''s name: a request reveals nothing more');
select is(public.respond_friend_request((select id from ab), true), 'not_found',
  'the requester cannot accept their own request');

-- ── A stranger (C) ─────────────────────────────────────────────────────────
select pg_temp.sign_in('33333333-3333-4333-8333-333333333333');
select is((select count(*)::int from public.list_friends()), 0, 'C lists nothing');
select is(public.respond_friend_request((select id from ab), true), 'not_found', 'C cannot accept it');
select is(public.respond_friend_request((select id from ab), false), 'not_found', 'C cannot decline it');
select is(public.remove_friendship((select id from ab)), 'not_found', 'C cannot remove it');
select is(public.cancel_friend_request((select id from ab)), 'not_found', 'C cannot cancel it');

-- ── B answers ──────────────────────────────────────────────────────────────
select pg_temp.sign_in('22222222-2222-4222-8222-222222222222');
select is(public.respond_friend_request((select id from ab), null), 'not_found', 'no answer is not a decline');
select is(public.cancel_friend_request((select id from ab)), 'not_found', 'only the sender can cancel a request');
select is((select kind from public.list_friends()), 'incoming', 'B sees an incoming request, still pending');
select is((select display_name from public.list_friends()), 'Tester A', 'with the name of who asked');
select is(public.respond_friend_request((select id from ab), true), 'accepted', 'B accepts');
select is((select kind from public.list_friends()), 'friend', 'A is B''s friend');
select is(public.send_friend_request('tester_a'), 'already', 'friends cannot ask again');
select pg_temp.sign_in('11111111-1111-4111-8111-111111111111');
select is(public.cancel_friend_request((select id from ab)), 'not_found', 'a Cancel from a stale screen cannot remove a friendship');
select is((select kind from public.list_friends()), 'friend', 'still friends');

-- ── A rename clears the requests waiting, so nobody links old and new ──────
select pg_temp.sign_in('33333333-3333-4333-8333-333333333333');
select is(public.send_friend_request('tester_b'), 'sent', 'C asks B');
select pg_temp.sign_in('22222222-2222-4222-8222-222222222222');
select is(public.set_username('tester_b2', 0), 'ok', 'B renames while C''s request waits');
select is((select count(*)::int from public.list_friends() where kind = 'incoming'), 0, 'C''s request is cleared');
select is((select count(*)::int from public.list_friends() where kind = 'friend'), 1, 'friends are kept');
select pg_temp.sign_in('33333333-3333-4333-8333-333333333333');
select is((select count(*)::int from public.list_friends()), 0, 'C no longer has a request with the old name');
select is(public.send_friend_request('tester_b2'), 'sent', 'the new name answers like anyone else''s, not "already"');
select pg_temp.sign_in('11111111-1111-4111-8111-111111111111');
select is((select username from public.list_friends()), 'tester_b2', 'a friend sees the new name');

-- ── Crossed requests: C asks A, then A asks C ──────────────────────────────
select pg_temp.sign_in('33333333-3333-4333-8333-333333333333');
select is(public.send_friend_request('tester_a'), 'sent', 'C asks A');
select pg_temp.sign_in('11111111-1111-4111-8111-111111111111');
select is(public.send_friend_request('tester_c'), 'accepted', 'A asking C back accepts C''s request');
select is((select count(*)::int from public.list_friends() where kind = 'friend'), 2, 'A has two friends');

-- ── Removing ───────────────────────────────────────────────────────────────
select is(public.remove_friendship((select id from ab)), 'removed', 'A removes B');
select pg_temp.sign_in('22222222-2222-4222-8222-222222222222');
select is((select count(*)::int from public.list_friends() where kind = 'friend'), 0, 'B no longer has A');

-- ── Rate limits ────────────────────────────────────────────────────────────
select pg_temp.sign_in('11111111-1111-4111-8111-111111111111');
-- A made 6 counted lookups above (3 not found or self, 2 to B, 1 to C).
select is(
  (select count(*)::int from (select public.send_friend_request('nobody_here') as r from generate_series(1, 14)) s
   where r = 'not_found'),
  14, 'A can make 20 lookups in an hour');
select is(public.send_friend_request('tester_b2'), 'limited', 'the 21st in an hour is refused, found or not');
-- A made 6 counted username tries above (taken, set, changed, away, back, changed); invalid ones aren't counted.
select is(
  (select count(*)::int from (select public.set_username('tester_a', 2 + g) as r from generate_series(1, 4) g) s
   where r = 'ok'),
  4, 'up to 10 username tries in ten minutes');
select is(public.set_username('tester_z', 7), 'limited', 'then refused, so names cannot be tried in bulk');

-- ── Guests and anonymous accounts ─────────────────────────────────────────
reset role;
update public.profiles set username = 'tester_d' where id = '44444444-4444-4444-8444-444444444444';
create temp table cb as select id from public.friendships where status = 'pending';
grant select on cb to authenticated;
set local role anon;
select set_config('request.jwt.claims', '{"role": "anon"}', true);
select throws_ok($$select * from public.friendships$$, '42501', null, 'a guest cannot read friendships');
select throws_ok($$select public.send_friend_request('tester_b2')$$, '42501', null, 'a guest cannot send');
select throws_ok($$select * from public.list_friends()$$, '42501', null, 'a guest cannot list');
reset role;
set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub": "44444444-4444-4444-8444-444444444444", "role": "authenticated", "is_anonymous": true}', true);
select throws_ok($$select public.set_username('tester_d', 0)$$, '42501', null, 'an anonymous account cannot pick a username');
-- A token marked anonymous for B, who has a request waiting from C.
select set_config('request.jwt.claims',
  '{"sub": "22222222-2222-4222-8222-222222222222", "role": "authenticated", "is_anonymous": true}', true);
select throws_ok($$select * from public.list_friends()$$, '42501', null, 'an anonymous token cannot list');
select throws_ok($$select public.send_friend_request('tester_d')$$, '42501', null, 'nor send, to someone it has no request with');
select throws_ok($$select public.respond_friend_request((select id from cb), true)$$, '42501', null, 'nor accept');
select throws_ok($$select public.respond_friend_request((select id from cb), false)$$, '42501', null, 'nor decline');
select throws_ok($$select public.remove_friendship((select id from cb))$$, '42501', null, 'nor remove');
select throws_ok($$select public.cancel_friend_request((select id from cb))$$, '42501', null, 'nor cancel');

-- ── Back to the owner ──────────────────────────────────────────────────────
reset role;
select is((select status from public.friendships where id = (select id from cb)), 'pending',
  'the anonymous token changed nothing');
select is((select count(*)::int from public.friendships where '44444444-4444-4444-8444-444444444444' in (requester, addressee)),
  0, 'and sent nothing');
select ok((select count(*) > 0 from public.quota_counters where bucket like 'friends.%'), 'the tries were counted');
select is((select count(*)::int from public.quota_counters where bucket like 'friends.%' and key !~ '^[0-9a-f]{64}$'), 0,
  'each key is a hash, not an account ID');
delete from auth.users where id = '11111111-1111-4111-8111-111111111111';
select is((select count(*)::int from public.friendships
  where '11111111-1111-4111-8111-111111111111' in (requester, addressee)), 0, 'deleting the account removes its friendships');

select * from finish();
