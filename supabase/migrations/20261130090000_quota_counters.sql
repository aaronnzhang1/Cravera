-- v0.4 step 2: rate limits and daily ceilings (release gate).
--
-- One counter per (bucket, key, window). The Edge Functions ask
-- consume_quota before any Google or Gemini call; nobody else may.
-- No personal data is stored: `key` is a salted hash the Edge Function makes
-- from the caller's address (never the address itself), or '' for a ceiling
-- everyone shares.
--
-- Additive and reversible:
--   drop function public.consume_quota(text, text, integer, integer, integer, text);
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

-- Counts `p_cost` against a limit, in one statement, so two requests at once
-- can never both take the last unit. True: counted, go ahead. False: over
-- the limit, and nothing was counted.
--
-- Windows are fixed, `p_window_seconds` long (a day at most), on the wall
-- clock of `p_timezone`: Google's daily quotas reset at midnight Pacific
-- time, so a daily ceiling uses that zone.
--
-- It must be in `public` for the Edge Functions to reach it through the Data
-- API, so anyone can try to call it. It refuses everyone but the service
-- role itself, as its first statement, and runs with the caller's rights
-- (security invoker), so a client role could not touch the table anyway.
-- Execute is deliberately NOT revoked: calling a function whose execute is
-- revoked crashes supabase/postgres 17.6.1.111 (supautils, seen 2026-11-27),
-- and this one can be called from outside.
create function public.consume_quota(
  p_bucket text,
  p_key text,
  p_limit integer,
  p_window_seconds integer,
  p_cost integer default 1,
  p_timezone text default 'UTC'
)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_start timestamp;
  v_count integer;
begin
  if current_user <> 'service_role' then
    raise exception 'consume_quota is for the service role only' using errcode = '42501';
  end if;
  if p_bucket is null or p_key is null or p_timezone is null
    or p_limit is null or p_limit < 0
    or p_window_seconds is null or p_window_seconds < 1 or p_window_seconds > 86400
    or p_cost is null or p_cost < 1 then
    raise exception 'consume_quota: bad arguments' using errcode = '22023';
  end if;
  -- More than the whole limit can never fit, and must not create a row.
  if p_cost > p_limit then
    return false;
  end if;

  v_start := to_timestamp(
    floor(extract(epoch from (now() at time zone p_timezone)) / p_window_seconds) * p_window_seconds
  ) at time zone 'UTC';

  insert into public.quota_counters as q (bucket, key, window_start, count)
  values (p_bucket, p_key, v_start, p_cost)
  on conflict (bucket, key, window_start) do update
    set count = q.count + excluded.count
    where q.count + excluded.count <= p_limit
  returning q.count into v_count;

  -- Old windows are of no use: clear them now and then (two days covers
  -- every time zone's "yesterday").
  if random() < 0.02 then
    delete from public.quota_counters
    where window_start < (now() at time zone 'UTC') - interval '2 days';
  end if;

  return v_count is not null;
end;
$$;

comment on function public.consume_quota(text, text, integer, integer, integer, text) is
  'Rate limits for the Edge Functions. Refuses every role but service_role.';
