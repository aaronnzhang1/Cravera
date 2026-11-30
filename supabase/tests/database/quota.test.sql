-- Denial-path tests for public.consume_quota and public.quota_counters
-- (v0.4 step 2). Run: supabase test db (needs the local stack: supabase start).
-- Fictional buckets and keys only.
begin;
select plan(36);

create function pg_temp.own(p_key text, p_limit integer, p_cost integer default 1, p_bucket text default 'test:client')
returns jsonb language sql as $$
  select jsonb_build_object('bucket', p_bucket, 'key', p_key, 'limit', p_limit, 'window_seconds', 600, 'cost', p_cost)
$$;
create function pg_temp.shared(p_bucket text, p_limit integer, p_cost integer default 1, p_timezone text default null)
returns jsonb language sql as $$
  select jsonb_build_object('bucket', p_bucket, 'limit', p_limit, 'window_seconds', 86400, 'cost', p_cost, 'timezone', p_timezone)
$$;
create function pg_temp.counted(p_bucket text, p_key text default '')
returns integer language sql as $$
  select coalesce((select sum(count)::integer from public.quota_counters where bucket = p_bucket and key = p_key), 0)
$$;
grant execute on all functions in schema pg_temp to service_role, authenticated, anon;

-- The Edge Functions' role.
set local role service_role;

-- The caller's own limit.
select is(public.consume_quota(pg_temp.own('key-a', 3), '[]'), '{"ok": true}', '1st of 3 is counted');
select is(public.consume_quota(pg_temp.own('key-a', 3), '[]'), '{"ok": true}', '2nd of 3 is counted');
select is(public.consume_quota(pg_temp.own('key-a', 3), '[]'), '{"ok": true}', '3rd of 3 is counted');
select is(public.consume_quota(pg_temp.own('key-a', 3), '[]'), '{"ok": false, "bucket": "test:client"}', 'the 4th is refused, naming the limit');
select is(pg_temp.counted('test:client', 'key-a'), 3, 'a refused call counts nothing');
select is(public.consume_quota(pg_temp.own('key-b', 3), '[]'), '{"ok": true}', 'another key has its own count');
select is(public.consume_quota(pg_temp.own('key-a', 3, 1, 'test:other'), '[]'), '{"ok": true}', 'another bucket has its own count');

-- A cost above one: all of it or none of it.
select is(public.consume_quota(null, jsonb_build_array(pg_temp.shared('test:cost', 10, 6))), '{"ok": true}', '6 of 10 fits');
select is(public.consume_quota(null, jsonb_build_array(pg_temp.shared('test:cost', 10, 5))), '{"ok": false, "bucket": "test:cost"}', '5 more does not');
select is(pg_temp.counted('test:cost'), 6, 'and none of the 5 was counted');
select is(public.consume_quota(null, jsonb_build_array(pg_temp.shared('test:cost', 10, 4))), '{"ok": true}', '4 more fits exactly');
select is(public.consume_quota(null, jsonb_build_array(pg_temp.shared('test:big', 10, 11))), '{"ok": false, "bucket": "test:big"}', 'more than the whole limit is refused');
select is((select count(*)::int from public.quota_counters where bucket = 'test:big'), 0, 'without leaving a row');
select is(public.consume_quota(pg_temp.own('key-z', 0), '[]'), '{"ok": false, "bucket": "test:client"}', 'a limit of 0 refuses everything');

-- Someone over their own limit can't spend what everyone shares.
select is(public.consume_quota(pg_temp.own('key-a', 3), jsonb_build_array(pg_temp.shared('test:day-a', 100))),
  '{"ok": false, "bucket": "test:client"}', 'over the caller''s limit: refused');
select is(pg_temp.counted('test:day-a'), 0, 'and the shared ceiling was not touched');

-- The shared ceilings are all or nothing; the caller is still counted.
select is(public.consume_quota(null, jsonb_build_array(pg_temp.shared('test:full', 2, 2))), '{"ok": true}', 'one ceiling is now full');
select is(public.consume_quota(pg_temp.own('key-c', 3), jsonb_build_array(pg_temp.shared('test:aaa', 100, 2), pg_temp.shared('test:full', 2), pg_temp.shared('test:zzz', 100))),
  '{"ok": false, "bucket": "test:full"}', 'a request needing a full ceiling is refused, naming it');
select is(pg_temp.counted('test:aaa') + pg_temp.counted('test:zzz'), 0, 'and the other ceilings it named were not spent');
select is(pg_temp.counted('test:full'), 2, 'the full one is unchanged');
select is(pg_temp.counted('test:client', 'key-c'), 1, 'the caller''s own count still went up (a refused request is a request)');
select is(public.consume_quota(pg_temp.own('key-c', 3), jsonb_build_array(pg_temp.shared('test:aaa', 100, 2), pg_temp.shared('test:zzz', 100))),
  '{"ok": true}', 'with room in every ceiling it is counted');
select is(pg_temp.counted('test:aaa') * 10 + pg_temp.counted('test:zzz'), 21, 'each by its own cost');

-- A new window starts from nothing: the old window's row doesn't count.
reset role;
update public.quota_counters set window_start = window_start - interval '10 minutes' where bucket = 'test:client' and key = 'key-a';
set local role service_role;
select is(public.consume_quota(pg_temp.own('key-a', 3), '[]'), '{"ok": true}', 'the next window counts from 1 again');

-- A day in Pacific time starts at Pacific midnight, whatever the hour in UTC.
select is(public.consume_quota(null, jsonb_build_array(pg_temp.shared('test:day', 5, 1, 'America/Los_Angeles'))), '{"ok": true}', 'a Pacific day is counted');
select is((select window_start from public.quota_counters where bucket = 'test:day'),
  date_trunc('day', now() at time zone 'America/Los_Angeles'), 'its window starts at Pacific midnight');

-- Bad arguments are errors, never "ok".
select throws_ok($$select public.consume_quota(pg_temp.own('k', 5) || '{"window_seconds": 0}', '[]')$$, '22023', null, 'a window of 0 seconds is refused');
select throws_ok($$select public.consume_quota(pg_temp.own('k', 5, 0), '[]')$$, '22023', null, 'a cost of 0 is refused');
select throws_ok($$select public.consume_quota(null, jsonb_build_array(pg_temp.shared('test:bad', -1)))$$, '22023', null, 'a negative limit is refused');
select throws_ok($$select public.consume_quota(pg_temp.own('k', 5), null)$$, '22023', null, 'a missing list of ceilings is refused');
select throws_ok($$select public.consume_quota(pg_temp.own('k', 5), jsonb_build_array(pg_temp.shared('test:ok', 5), '{"bucket": "test:bad"}'::jsonb))$$,
  '22023', null, 'one bad ceiling refuses the whole call');

-- A signed-in person: no function, no table.
reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub": "11111111-1111-4111-8111-111111111111", "role": "authenticated"}', true);
select throws_ok($$select public.consume_quota(pg_temp.own('key-a', 1000000), '[]')$$, '42501', null,
  'a signed-in person cannot call consume_quota (so cannot raise a limit or spend a ceiling)');
select throws_ok($$select * from public.quota_counters$$, '42501', null, 'a signed-in person cannot read the counters');

-- Anonymous (the publishable key): the same.
reset role;
set local role anon;
select set_config('request.jwt.claims', '{"role": "anon"}', true);
select throws_ok($$select public.consume_quota(pg_temp.own('key-a', 1000000), '[]')$$, '42501', null, 'an anonymous caller cannot call consume_quota');
select throws_ok($$update public.quota_counters set count = 0$$, '42501', null, 'an anonymous caller cannot reset the counters');

-- Back to the owner: the refused calls changed nothing.
reset role;
select is(pg_temp.counted('test:client', 'key-a'), 4, 'the counters are as the service role left them');

select * from finish();
rollback;
