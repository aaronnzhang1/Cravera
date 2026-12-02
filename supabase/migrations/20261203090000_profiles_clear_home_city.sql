-- TASK-013 · Profile cleanup: the app no longer asks for a home city (nothing
-- ever read it; saved addresses do that job). Remove what was stored, and
-- stop anyone from writing it again, so no one keeps data they can't clear.
--
-- The column stays (dropping it would break a profile load in an older build
-- that still selects it). Emptying it can't be undone, by design: it is the
-- point of the change. Reapplying is harmless.

update public.profiles set home_city = null where home_city is not null;

revoke update (home_city) on table public.profiles from authenticated;

-- Nothing can put a value back, whatever the grants become later.
alter table public.profiles
  add constraint profiles_home_city_unused check (home_city is null);
