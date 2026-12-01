-- TASK-011 part 1: a person's own rating of a place they have been to, the
-- date they marked it as been, and a revision number so an older write can't
-- overtake a newer one.
--
-- Still only the place ID and the person's own data: nothing of Google's is
-- stored. Additive: three columns, three checks, one trigger; nothing is
-- removed or rewritten except the backfill below.
--
-- To undo (in this order): drop trigger saved_places_track on
-- public.saved_places; drop function private.saved_places_track(); revoke
-- update (rating) on table public.saved_places from authenticated; alter table
-- public.saved_places drop column rating, drop column been_at, drop column
-- revision (their checks go with them).

alter table public.saved_places
  add column rating smallint,
  add column been_at timestamptz,
  add column revision integer not null default 0;

-- Places already marked as been: the row's last change is the best date
-- there is (it may be a later note edit). The updated_at trigger is held off,
-- so this backfill doesn't make every such row look freshly changed.
alter table public.saved_places disable trigger saved_places_touch_updated_at;
update public.saved_places set been_at = updated_at where status = 'been';
alter table public.saved_places enable trigger saved_places_touch_updated_at;

alter table public.saved_places
  add constraint saved_places_rating_range check (rating is null or rating between 1 and 5),
  -- A rating is the person's own, of a place they have been to.
  add constraint saved_places_rating_only_when_been check (rating is null or status = 'been'),
  -- The date is there exactly when the place is marked as been.
  add constraint saved_places_been_at_when_been check ((status = 'been') = (been_at is not null));

-- been_at and revision are the database's: the client is granted neither
-- (below), and this trigger sets them whatever a caller with wider rights
-- sends.
--   been_at: now() when a place becomes "been"; kept while it stays so;
--            cleared when it goes back to "want to go".
--   rating:  cleared when a place goes back to "want to go" (a rating of a
--            place not marked as been would break the check above).
--   revision: one more on every update, so a write can say which version
--            it was made against (update ... where revision = <known>).
create function private.saved_places_track()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.revision := 0;
    new.been_at := case when new.status = 'been' then now() else null end;
    return new;
  end if;
  new.revision := old.revision + 1;
  if new.status = 'been' then
    new.been_at := coalesce(old.been_at, now());
  else
    new.been_at := null;
    if old.status = 'been' then
      new.rating := null;
    end if;
  end if;
  return new;
end;
$$;

create trigger saved_places_track
  before insert or update on public.saved_places
  for each row execute function private.saved_places_track();

-- The client may now also set its own rating. Not been_at, not revision,
-- and (as before) not user_id, place_id or the timestamps. A new row can't
-- carry a rating: it starts as "want to go".
grant update (rating) on table public.saved_places to authenticated;
