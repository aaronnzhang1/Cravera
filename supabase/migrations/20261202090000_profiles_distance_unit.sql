-- TASK-010: a person's own choice of miles or kilometres, kept on their
-- profile so it follows them to any phone. Null means "the phone's region"
-- (miles in the US, UK, Liberia and Myanmar, else km), as before.
--
-- Additive: one nullable column, one check, one column grant. RLS is
-- unchanged (owner only).
--
-- To undo: revoke update (distance_unit) on table public.profiles from
-- authenticated; alter table public.profiles drop column distance_unit.

alter table public.profiles
  add column distance_unit text
    check (distance_unit is null or distance_unit in ('miles', 'km'));

grant update (distance_unit) on table public.profiles to authenticated;
