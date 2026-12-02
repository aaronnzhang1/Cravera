-- Denial-path tests for public.saved_addresses (TASK-009b). Run: supabase test db
-- (needs the local stack: supabase start). Fictional users and place IDs only.
begin;
select plan(18);

insert into auth.users (id, email, raw_user_meta_data)
values
  ('11111111-1111-4111-8111-111111111111', 'tester-a@example.test', '{}'),
  ('22222222-2222-4222-8222-222222222222', 'tester-b@example.test', '{}');

-- B saves a Home (as the owner role, before the tests sign in as A).
insert into public.saved_addresses (user_id, kind, label, place_id)
values ('22222222-2222-4222-8222-222222222222', 'home', 'Home', 'fake-place-b-home');

-- Signed in as A.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub": "11111111-1111-4111-8111-111111111111", "role": "authenticated"}', true);

select lives_ok($$insert into public.saved_addresses (kind, label, place_id) values ('home', 'Home', 'fake-place-a-home')$$,
  'A can save a Home');
select is((select user_id from public.saved_addresses where place_id = 'fake-place-a-home'),
  '11111111-1111-4111-8111-111111111111'::uuid, 'user_id comes from the token');
select throws_ok($$insert into public.saved_addresses (kind, label, place_id) values ('home', 'Other home', 'fake-place-a-home-2')$$,
  '23505', null, 'at most one Home');
select lives_ok($$insert into public.saved_addresses (kind, label, place_id) values ('work', 'Office', 'fake-place-a-work')$$,
  'A can save a Work');
select throws_ok($$insert into public.saved_addresses (user_id, kind, label, place_id)
  values ('22222222-2222-4222-8222-222222222222', 'other', 'Spoof', 'fake-place-spoof')$$,
  '42501', null, 'a client-supplied user_id is refused (no column grant)');
select throws_ok($$insert into public.saved_addresses (kind, label, place_id) values ('palace', 'x', 'fake-place-x')$$,
  '23514', null, 'only home, work or other');
select throws_ok($$insert into public.saved_addresses (kind, label, place_id) values ('other', '   ', 'fake-place-x')$$,
  '23514', null, 'a label is needed');
select throws_ok($$insert into public.saved_addresses (kind, label, place_id) values ('other', repeat('x', 41), 'fake-place-x')$$,
  '23514', null, 'a label is at most 40 characters');
select throws_ok($$insert into public.saved_addresses (kind, label, place_id) values ('other', 'Bad', 'not a place/id')$$,
  '23514', null, 'the place ID is format-checked');

select is((select count(*)::int from public.saved_addresses), 2, 'A reads only their own rows');
select is((select count(*)::int from public.saved_addresses where place_id = 'fake-place-b-home'), 0, 'A cannot read B''s by asking');
update public.saved_addresses set label = 'Hijacked' where place_id = 'fake-place-b-home';
delete from public.saved_addresses where place_id = 'fake-place-b-home';
select lives_ok($$update public.saved_addresses set label = 'My flat' where place_id = 'fake-place-a-home'$$, 'A can rename their own');
select throws_ok($$update public.saved_addresses set place_id = 'fake-place-moved' where place_id = 'fake-place-a-home'$$,
  '42501', null, 'the place itself cannot be changed (save a new one)');

-- At most 10 per person.
insert into public.saved_addresses (kind, label, place_id)
select 'other', 'Place ' || g, 'fake-place-a-' || g from generate_series(1, 8) g;
select is((select count(*)::int from public.saved_addresses), 10, 'A has 10');
select throws_ok($$insert into public.saved_addresses (kind, label, place_id) values ('other', 'Eleventh', 'fake-place-a-11')$$,
  '23514', null, 'at most 10');

-- Anonymous: nothing at all.
reset role;
set local role anon;
select set_config('request.jwt.claims', '{"role": "anon"}', true);
select throws_ok($$select * from public.saved_addresses$$, '42501', null, 'anonymous requests cannot read');

-- Back to the owner to check what really happened.
reset role;
select is((select label from public.saved_addresses where place_id = 'fake-place-b-home'), 'Home', 'B''s Home is untouched by A''s update and delete');

delete from auth.users where id = '11111111-1111-4111-8111-111111111111';
select is((select count(*)::int from public.saved_addresses where user_id = '11111111-1111-4111-8111-111111111111'),
  0, 'deleting the account removes its saved addresses');

select * from finish();
