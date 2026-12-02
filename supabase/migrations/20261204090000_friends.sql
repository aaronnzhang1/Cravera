-- TASK-015 F1 · Usernames and friendships (v0.5 plan).
--
-- People find each other by exact username only: nothing lists or searches
-- the users. Friendship is mutual: a request, then accept or decline; either
-- side can remove it at any time.
--
-- Deny by default. A person reads friendships only through list_friends
-- (their own rows, without account IDs) and writes none directly: every
-- change goes through a function below,
-- which takes the caller from the access token. A friendship ID from the
-- client grants nothing: each function checks the caller is in that row.
-- Guests (no token) and anonymous accounts get nothing.
--
-- Rate limits: public.consume_quota answers only the service role (the Edge
-- Functions), so these functions count in the same quota_counters table
-- through private.take_quota. Its key is a hash of the account ID, never the
-- ID itself, and old windows are cleared by consume_quota as before.
--
-- Additive: existing rows and older builds are unaffected.
-- Rollback once an app build that reads profiles.username is out: keep both
-- new columns (that build selects them on every profile load) and drop only
-- the six public functions, which turns friends off.
-- Full teardown, only before any such build is in use: drop the six public
-- functions and the two private ones, `drop table public.friendships;`, then
-- `alter table public.profiles drop column username, drop column username_rev;`
-- (this loses every username).

-- 1. Usernames: optional, unique, 3-20 of a-z 0-9 _, stored lowercase.
--    No update grant: set_username (below) is the only way to set one, so
--    trying names is rate limited like sending requests.
--    username_rev goes up with every change: set_username writes only if it
--    still matches what the app last read, so a late write can't undo a
--    later one (even one that changed the name away and back).
alter table public.profiles
  add column username text
    constraint profiles_username_format check (username is null or username ~ '^[a-z0-9_]{3,20}$'),
  add column username_rev integer not null default 0;

create unique index profiles_username_key on public.profiles (username);

-- 2. Friendships: one row per pair, whichever way round; never yourself.
create table public.friendships (
  id uuid primary key default gen_random_uuid(),
  requester uuid not null references auth.users (id) on delete cascade,
  addressee uuid not null references auth.users (id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'accepted')),
  -- The username the requester typed. A request they sent shows this, not
  -- the addressee's current one, so a rename stays private until accepted.
  requested_as text not null check (requested_as ~ '^[a-z0-9_]{3,20}$'),
  created_at timestamptz not null default now(),
  accepted_at timestamptz,
  constraint friendships_not_self check (requester <> addressee),
  constraint friendships_accepted_at check ((status = 'accepted') = (accepted_at is not null))
);

create unique index friendships_one_per_pair
  on public.friendships (least(requester, addressee), greatest(requester, addressee));
create index friendships_requester_idx on public.friendships (requester);
create index friendships_addressee_idx on public.friendships (addressee);

alter table public.friendships enable row level security;

-- No grant at all: the app reads through list_friends, which leaves out
-- both account IDs. The policy below still limits any future grant.
revoke all on table public.friendships from anon, authenticated;

create policy "friendships: read own"
  on public.friendships for select to authenticated
  using (
    (select auth.uid()) in (requester, addressee)
    and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false)
  );

-- 3. Helpers, in `private` (not exposed by the Data API).

-- The signed-in caller, or an error: no token, or an anonymous account.
create function private.friends_caller()
returns uuid
language plpgsql
stable
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if v_me is null or coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) then
    raise exception 'sign in to use friends' using errcode = '42501';
  end if;
  return v_me;
end;
$$;

-- Counts one try against the caller's own limit; false once it is used up.
-- One statement, so two tries at once can't both take the last unit (same
-- counting as consume_quota). The caller must already be checked.
create function private.take_quota(p_bucket text, p_limit integer, p_window_seconds integer)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  v_key text := encode(sha256(convert_to('friends:' || auth.uid()::text, 'UTF8')), 'hex');
  v_start timestamp := to_timestamp(
    floor(extract(epoch from (now() at time zone 'UTC')) / p_window_seconds) * p_window_seconds
  ) at time zone 'UTC';
  v_count integer;
begin
  insert into public.quota_counters as q (bucket, key, window_start, count)
  values (p_bucket, v_key, v_start, 1)
  on conflict (bucket, key, window_start) do update
    set count = q.count + 1
    where q.count + 1 <= p_limit
  returning q.count into v_count;
  return v_count is not null;
end;
$$;

revoke execute on function private.friends_caller() from public, anon, authenticated;
revoke execute on function private.take_quota(text, integer, integer) from public, anon, authenticated;

-- 4. What the app calls. Each runs as the owner (security definer) so it can
--    read the other person's profile, and so it checks everything itself.
--    Execute is NOT revoked from anon (calling a revoked function crashes
--    supabase/postgres 17.6.1.111, seen 2026-11-27): friends_caller refuses
--    them as the first statement instead.

-- Sets or clears (null or blank) the caller's username, only if
-- username_rev is still p_revision (what the app last read), and adds one to
-- it. A change of name clears the requests waiting for the caller: whoever
-- sent them knew the old name, and must not learn the new one from them.
-- Answers 'ok' | 'invalid' | 'taken' | 'changed' | 'limited'.
create function public.set_username(p_username text, p_revision integer)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := private.friends_caller();
  v_name text := nullif(lower(btrim(coalesce(p_username, ''))), '');
  v_old text;
begin
  if v_name is not null and v_name !~ '^[a-z0-9_]{3,20}$' then
    return 'invalid';
  end if;
  -- Counted first, outside the block below, so a 'taken' try still counts
  -- (an exception would undo it).
  if not private.take_quota('friends.username', 10, 600) then
    return 'limited';
  end if;
  select username into v_old from public.profiles
  where id = v_me and username_rev = p_revision
  for update;
  if not found then
    return 'changed';
  end if;
  begin
    update public.profiles set username = v_name, username_rev = username_rev + 1 where id = v_me;
  exception
    when unique_violation then
      return 'taken';
  end;
  if v_old is distinct from v_name then
    delete from public.friendships where addressee = v_me and status = 'pending';
  end if;
  return 'ok';
end;
$$;

-- Sends a request to the person with exactly this username. If they already
-- asked the caller, it accepts theirs instead.
-- Answers 'sent' | 'accepted' | 'already' | 'not_found' | 'self' |
-- 'need_username' | 'invalid' | 'limited'.
create function public.send_friend_request(p_username text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := private.friends_caller();
  v_name text := lower(btrim(coalesce(p_username, '')));
  v_them uuid;
  v_row public.friendships;
begin
  if v_name !~ '^[a-z0-9_]{3,20}$' then
    return 'invalid';
  end if;
  -- The other person needs to see who is asking. Shared lock on the
  -- caller's own profile: clearing the username on another phone waits until
  -- this request exists (so it shows who asked), and a clear that went first
  -- is seen here.
  perform 1 from public.profiles where id = v_me and username is not null for share;
  if not found then
    return 'need_username';
  end if;
  -- Every lookup counts, found or not, so usernames can't be tried in bulk.
  if not private.take_quota('friends.request', 20, 3600) then
    return 'limited';
  end if;
  -- Shared lock on their profile: a rename (set_username locks the row for
  -- update) either waits until this request exists, and then clears it, or
  -- goes first, and then this finds nobody by the old name.
  select id into v_them from public.profiles where username = v_name for share;
  if v_them is null then
    return 'not_found';
  end if;
  if v_them = v_me then
    return 'self';
  end if;
  -- One request at a time per pair, so two at once can't both insert.
  perform pg_advisory_xact_lock(hashtextextended(
    'friendships:' || least(v_me, v_them)::text || ':' || greatest(v_me, v_them)::text, 0));
  -- Locked, so a cancel or an accept at the same moment either happens
  -- first (and this sees its result) or waits for this.
  select * into v_row from public.friendships f
  where (f.requester = v_me and f.addressee = v_them) or (f.requester = v_them and f.addressee = v_me)
  for update;
  if found then
    if v_row.status = 'pending' and v_row.addressee = v_me then
      update public.friendships set status = 'accepted', accepted_at = now() where id = v_row.id;
      return 'accepted';
    end if;
    return 'already';
  end if;
  insert into public.friendships (requester, addressee, requested_as) values (v_me, v_them, v_name);
  return 'sent';
end;
$$;

-- Accepts or declines a request made to the caller (declining removes it).
-- Answers 'accepted' | 'declined' | 'not_found' (also for any row that isn't
-- a pending request to the caller, so it says nothing about other people's).
create function public.respond_friend_request(p_id uuid, p_accept boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := private.friends_caller();
begin
  if p_accept is true then
    update public.friendships set status = 'accepted', accepted_at = now()
    where id = p_id and addressee = v_me and status = 'pending';
    if found then
      return 'accepted';
    end if;
  elsif p_accept is false then
    delete from public.friendships where id = p_id and addressee = v_me and status = 'pending';
    if found then
      return 'declined';
    end if;
  end if;
  return 'not_found';
end;
$$;

-- Cancels a request the caller sent and that is still pending. Answers
-- 'removed' | 'not_found', so a Cancel tapped as the other person accepts
-- can't remove the new friendship (that is Remove, which asks first).
create function public.cancel_friend_request(p_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := private.friends_caller();
begin
  delete from public.friendships where id = p_id and requester = v_me and status = 'pending';
  return case when found then 'removed' else 'not_found' end;
end;
$$;

-- Removes a friendship or a request; either side may.
-- Answers 'removed' | 'not_found'.
create function public.remove_friendship(p_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := private.friends_caller();
begin
  delete from public.friendships where id = p_id and v_me in (requester, addressee);
  return case when found then 'removed' else 'not_found' end;
end;
$$;

-- The caller's friends and requests. `kind` is 'friend', 'incoming' or
-- 'outgoing'. The other person's name is shown only for a friend or someone
-- who asked the caller; a request the caller sent shows only the username
-- they typed (requested_as), so sending one reveals nothing more.
create function public.list_friends()
returns table (id uuid, kind text, username text, display_name text, since timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid := private.friends_caller();
begin
  return query
  select
    f.id,
    case when f.status = 'accepted' then 'friend' when f.requester = v_me then 'outgoing' else 'incoming' end,
    case when f.status = 'pending' and f.requester = v_me then f.requested_as else p.username end,
    case when f.status = 'accepted' or f.addressee = v_me then p.display_name end,
    coalesce(f.accepted_at, f.created_at)
  from public.friendships f
  join public.profiles p on p.id = case when f.requester = v_me then f.addressee else f.requester end
  where v_me in (f.requester, f.addressee)
  order by coalesce(f.accepted_at, f.created_at) desc;
end;
$$;
