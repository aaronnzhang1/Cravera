-- Search distance up to 50 km (31 mi), Google's own limit for a search area
-- (maintainer, 2026-12-01: "Up to 30 mi / 50 km"). Was 500 to 20,000 m.
--
-- Widening only: every saved value still fits, and RLS and grants are
-- unchanged (owner only). places-search clamps to the same limit.
--
-- To undo: first clamp saved values (update public.profiles set
-- default_radius_m = 20000 where default_radius_m > 20000), then put the old
-- check back (between 500 and 20000).

alter table public.profiles drop constraint profiles_default_radius_m_check;
alter table public.profiles
  add constraint profiles_default_radius_m_check check (default_radius_m between 500 and 50000);
