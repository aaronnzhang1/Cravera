-- v0.4 step 2: rate limits and daily ceilings (release gate).
--
-- One counter per (bucket, key, window). The Edge Functions ask
-- consume_quota before any Google or Gemini call; nobody else may.
-- No personal data is stored: `key` is a salted hash the Edge Function makes
-- from the caller's address (never the address itself), or '' for a ceiling
-- everyone shares.
--
-- Additive and reversible:
--   drop function public.consume_quota(jsonb, jsonb);
--   drop table public.quota_counters;

create table public.quota_counters (
  bucket text not null check (char_length(bucket) between 1 and 64),
  key text not null check (char_length(key) <= 64),
  -- Start of the window, on the wall clock of the time zone the caller named.
  window_start timestamp not null,
  count integer not null check (count >= 0),
  primary key (bucket, key, window_start)
);

create index quota_counters_window_start_idx on public.quota_counters (window_start);

-- Deny by default: row level security with no policy, and no grant for the
-- API's client roles. Only the service role (the Edge Functions) has any.
alter table public.quota_counters enable row level security;
revoke all on table public.quota_counters from public, anon, authenticated;
grant select, insert, update, delete on table public.quota_counters to service_role;

-- Counts one request's charges. Answers {"ok": true} when all were counted,
-- or {"ok": false, "bucket": "<the limit that refused>"}.
--
--   p_own     the caller's own limit, or null:
--             {"bucket", "key", "limit", "window_seconds", "cost"}
--   p_shared  ceilings everyone shares, an array (may be empty) of
--             {"bucket", "limit", "window_seconds", "cost", "timezone"}
--
-- The caller's own limit is counted first. If it refuses, nothing else is
-- touched, so someone over their own limit can't spend what everyone shares.
-- The shared ceilings are all or nothing: if one refuses, none of them is
-- counted, so a refused request can't use up another ceiling. Each count is
-- one statement, so two requests at once can never both take the last unit.
--
-- Windows are fixed, `window_seconds` long (a day at most), on the wall
-- clock of `timezone` (UTC unless given): Google's daily quotas reset at
-- midnight Pacific time, so a daily ceiling names that zone.
--
-- It must be in `public` for the Edge Functions to reach it through the Data
-- API, so anyone can try to call it. It refuses everyone but the service
-- role itself, as its first statement, and runs with the caller's rights
-- (security invoker), so a client role could not touch the table anyway.
-- Execute is deliberately NOT revoked: calling a function whose execute is
-- revoked crashes supabase/postgres 17.6.1.111 (supautils, seen 2026-11-27),
-- and this one can be called from outside.
create function public.consume_quota(p_own jsonb, p_shared jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  c record;
  v_start timestamp;
  v_count integer;
  v_refused text;
begin
  if current_user <> 'service_role' then
    raise exception 'consume_quota is for the service role only' using errcode = '42501';
  end if;
  if (p_own is not null and jsonb_typeof(p_own) <> 'object')
    or p_shared is null or jsonb_typeof(p_shared) <> 'array' then
    raise exception 'consume_quota: bad arguments' using errcode = '22023';
  end if;

  -- 1. The caller's own limit.
  if p_own is not null then
    select * into c from jsonb_to_record(p_own)
      as x(bucket text, key text, "limit" integer, window_seconds integer, cost integer);
    if c.bucket is null or c.key is null or c."limit" is null or c."limit" < 0
      or c.window_seconds is null or c.window_seconds < 1 or c.window_seconds > 86400
      or c.cost is null or c.cost < 1 then
      raise exception 'consume_quota: bad arguments' using errcode = '22023';
    end if;
    -- More than the whole limit can never fit, and must not create a row.
    if c.cost > c."limit" then
      return jsonb_build_object('ok', false, 'bucket', c.bucket);
    end if;
    v_start := to_timestamp(floor(extract(epoch from (now() at time zone 'UTC')) / c.window_seconds) * c.window_seconds)
      at time zone 'UTC';
    v_count := null;
    insert into public.quota_counters as q (bucket, key, window_start, count)
    values (c.bucket, c.key, v_start, c.cost)
    on conflict (bucket, key, window_start) do update
      set count = q.count + excluded.count
      where q.count + excluded.count <= c."limit"
    returning q.count into v_count;
    if v_count is null then
      return jsonb_build_object('ok', false, 'bucket', c.bucket);
    end if;
  end if;

  -- 2. The shared ceilings, all or nothing: leaving this block by the
  --    exception undoes every count made inside it. In bucket order, so two
  --    requests always lock the same rows in the same order.
  begin
    for c in
      select * from jsonb_to_recordset(p_shared)
        as x(bucket text, "limit" integer, window_seconds integer, cost integer, timezone text)
      order by x.bucket
    loop
      if c.bucket is null or c."limit" is null or c."limit" < 0
        or c.window_seconds is null or c.window_seconds < 1 or c.window_seconds > 86400
        or c.cost is null or c.cost < 1 then
        raise exception 'consume_quota: bad arguments' using errcode = '22023';
      end if;
      v_start := to_timestamp(
        floor(extract(epoch from (now() at time zone coalesce(c.timezone, 'UTC'))) / c.window_seconds) * c.window_seconds
      ) at time zone 'UTC';
      v_count := null;
      if c.cost <= c."limit" then
        insert into public.quota_counters as q (bucket, key, window_start, count)
        values (c.bucket, '', v_start, c.cost)
        on conflict (bucket, key, window_start) do update
          set count = q.count + excluded.count
          where q.count + excluded.count <= c."limit"
        returning q.count into v_count;
      end if;
      if v_count is null then
        v_refused := c.bucket;
        raise exception 'over the limit' using errcode = 'QUOTA';
      end if;
    end loop;
  exception
    when sqlstate 'QUOTA' then
      return jsonb_build_object('ok', false, 'bucket', v_refused);
  end;

  -- Old windows are of no use: clear them now and then (two days covers
  -- every time zone's "yesterday").
  if random() < 0.02 then
    delete from public.quota_counters
    where window_start < (now() at time zone 'UTC') - interval '2 days';
  end if;

  return jsonb_build_object('ok', true);
end;
$$;

comment on function public.consume_quota(jsonb, jsonb) is
  'Rate limits for the Edge Functions. Refuses every role but service_role.';
