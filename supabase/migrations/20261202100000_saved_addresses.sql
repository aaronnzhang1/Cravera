-- TASK-009b: a signed-in person's saved places to search from (Home, Work,
-- or their own name), one tap in the location sheet.
--
-- Stored: a Google place ID and the person's own label only. Google allows
-- keeping place IDs; its coordinates and address text are fetched fresh when
-- used (place-suggest's resolve), never stored. Deny by default: a person
-- reaches only their own rows, and user_id always comes from the access
-- token, never from the client. Guests store nothing.
--
-- To undo: drop table public.saved_addresses; drop function
-- private.saved_addresses_limit().

create table public.saved_addresses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  kind text not null check (kind in ('home', 'work', 'other')),
  label text not null check (char_length(btrim(label)) between 1 and 40),
  place_id text not null check (char_length(place_id) between 1 and 300 and place_id ~ '^[A-Za-z0-9_-]+$'),
  created_at timestamptz not null default now()
);

create index saved_addresses_user_id_idx on public.saved_addresses (user_id);

-- At most one Home and one Work per person.
create unique index saved_addresses_one_home_work on public.saved_addresses (user_id, kind) where kind in ('home', 'work');

alter table public.saved_addresses enable row level security;

-- Column grants: the client may set the kind, label and place, and later
-- change only the label; user_id, id and created_at are the database's.
revoke all on table public.saved_addresses from anon, authenticated;
grant select, delete on table public.saved_addresses to authenticated;
grant insert (kind, label, place_id) on table public.saved_addresses to authenticated;
grant update (label) on table public.saved_addresses to authenticated;

create policy "saved_addresses: read own"
  on public.saved_addresses for select to authenticated
  using ((select auth.uid()) = user_id);

create policy "saved_addresses: insert own"
  on public.saved_addresses for insert to authenticated
  with check ((select auth.uid()) = user_id);

create policy "saved_addresses: update own"
  on public.saved_addresses for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "saved_addresses: delete own"
  on public.saved_addresses for delete to authenticated
  using ((select auth.uid()) = user_id);

-- At most 10 per person. A lock per person makes two saves at once wait for
-- each other, so both can't pass the count.
create function private.saved_addresses_limit()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended('saved_addresses:' || new.user_id::text, 0));
  if (select count(*) from public.saved_addresses where user_id = new.user_id) >= 10 then
    raise exception 'at most 10 saved addresses' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create trigger saved_addresses_limit
  before insert on public.saved_addresses
  for each row execute function private.saved_addresses_limit();
