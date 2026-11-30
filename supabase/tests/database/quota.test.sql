-- Denial-path tests for public.consume_quota and public.quota_counters
-- (v0.4 step 2). Run: supabase test db (needs the local stack: supabase start).
-- Fictional buckets and keys only.
begin;
select plan(27);

-- The Edge Functions' role.
set local role service_role;

select is(public.consume_quota('test:client', 'key-a', 3, 600), true, '1st of 3 is counted');
select is(public.consume_quota('test:client', 'key-a', 3, 600), true, '2nd of 3 is counted');
select is(public.consume_quota('test:client', 'key-a', 3, 600), true, '3rd of 3 is counted');
select is(public.consume_quota('test:client', 'key-a', 3, 600), false, 'the 4th is refused');
select is(public.consume_quota('test:client', 'key-a', 3, 600), false, 'and stays refused');
select is((select count from public.quota_counters where bucket = 'test:client' and key = 'key-a'), 3,
  'a refused call counts nothing');
select is(public.consume_quota('test:client', 'key-b', 3, 600), true, 'another key has its own count');
select is(public.consume_quota('test:other', 'key-a', 3, 600), true, 'another bucket has its own count');

-- A cost above one: all of it or none of it.
select is(public.consume_quota('test:cost', '', 10, 86400, 6), true, '6 of 10 fits');
select is(public.consume_quota('test:cost', '', 10, 86400, 5), false, '5 more does not');
select is((select count from public.quota_counters where bucket = 'test:cost'), 6, 'and none of the 5 was counted');
select is(public.consume_quota('test:cost', '', 10, 86400, 4), true, '4 more fits exactly');
select is(public.consume_quota('test:big', '', 10, 86400, 11), false, 'more than the whole limit is refused');
select is((select count(*)::int from public.quota_counters where bucket = 'test:big'), 0, 'without leaving a row');
select is(public.consume_quota('test:zero', '', 0, 600), false, 'a limit of 0 refuses everything');

-- A new window starts from nothing: the old window's row doesn't count.
update public.quota_counters set window_start = window_start - interval '10 minutes'
  where bucket = 'test:client' and key = 'key-a';
select is(public.consume_quota('test:client', 'key-a', 3, 600), true, 'the next window counts from 1 again');

-- A day in Pacific time starts at Pacific midnight, whatever the hour in UTC.
select is(public.consume_quota('test:day', '', 5, 86400, 1, 'America/Los_Angeles'), true, 'a Pacific day is counted');
select is((select window_start from public.quota_counters where bucket = 'test:day'),
  date_trunc('day', now() at time zone 'America/Los_Angeles'), 'its window starts at Pacific midnight');

select throws_ok($$select public.consume_quota('test:bad', '', 5, 0)$$, '22023', null, 'a window of 0 seconds is refused');
select throws_ok($$select public.consume_quota('test:bad', '', 5, 600, 0)$$, '22023', null, 'a cost of 0 is refused');
select throws_ok($$select public.consume_quota('test:bad', '', -1, 600)$$, '22023', null, 'a negative limit is refused');

-- A signed-in person: no function, no table.
reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub": "11111111-1111-4111-8111-111111111111", "role": "authenticated"}', true);
select throws_ok($$select public.consume_quota('test:client', 'key-a', 1000000, 600)$$, '42501', null,
  'a signed-in person cannot call consume_quota (so cannot raise a limit or spend a ceiling)');
select throws_ok($$select * from public.quota_counters$$, '42501', null, 'a signed-in person cannot read the counters');
select throws_ok($$delete from public.quota_counters$$, '42501', null, 'a signed-in person cannot clear the counters');

-- Anonymous (the publishable key): the same.
reset role;
set local role anon;
select set_config('request.jwt.claims', '{"role": "anon"}', true);
select throws_ok($$select public.consume_quota('test:client', 'key-a', 1000000, 600)$$, '42501', null,
  'an anonymous caller cannot call consume_quota');
select throws_ok($$update public.quota_counters set count = 0$$, '42501', null, 'an anonymous caller cannot reset the counters');

-- Back to the owner: the refused calls changed nothing.
reset role;
select is((select sum(count)::int from public.quota_counters where bucket = 'test:client' and key = 'key-a'), 4,
  'the counters are as the service role left them');

select * from finish();
rollback;
