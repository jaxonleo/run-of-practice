-- From Jax's first hands-on round with the iOS app (2027-01-01). Expand-only:
-- two new tables and one trigger. Nothing existing changes.
--
-- 1. player_focus_history: every version of a player's focus note, so a coach
--    can see how it moved over time. Written only by a trigger, so notes from
--    the website and the app are both kept.
-- 2. planned_staff_absences: coaches known to be missing a practice, the same
--    idea as planned_absences for players, so a plan shows who can lead.

create table public.player_focus_history (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  category_id uuid not null references public.skill_categories(id) on delete cascade,
  -- Null when the note was cleared.
  note text,
  changed_by uuid references public.profiles(id) on delete set null,
  changed_at timestamptz not null default now()
);
create index player_focus_history_player_idx on public.player_focus_history (player_id, changed_at desc);

alter table public.player_focus_history enable row level security;
create policy "player_focus_history_select_access" on public.player_focus_history
  for select using (public.can_access_team((select team_id from public.players where id = player_id)));
-- Read-only for everyone signed in: a log a coach could edit isn't a log.
revoke all on public.player_focus_history from anon, authenticated;
grant select on public.player_focus_history to authenticated;

create function public.log_player_focus_change()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_row public.player_focus_areas := case when tg_op = 'DELETE' then old else new end;
  v_note text := case when tg_op = 'DELETE' then null else nullif(trim(new.note), '') end;
  v_was text := case when tg_op = 'INSERT' then null else nullif(trim(old.note), '') end;
begin
  if v_row.category_id is null or v_note is not distinct from v_was then return null; end if;
  -- A note that goes because its player, category or author is being deleted
  -- is not a change worth keeping, and there may be nothing left to point at.
  if not exists (select 1 from public.players where id = v_row.player_id)
     or not exists (select 1 from public.skill_categories where id = v_row.category_id) then
    return null;
  end if;
  insert into public.player_focus_history (player_id, category_id, note, changed_by)
  values (v_row.player_id, v_row.category_id, v_note,
          (select id from public.profiles where id = auth.uid()));
  return null;
end;
$$;
revoke all on function public.log_player_focus_change() from public, anon, authenticated;

create trigger log_player_focus_change
  after insert or update of note or delete on public.player_focus_areas
  for each row execute function public.log_player_focus_change();

-- Notes written before this: when each was first entered is all that's known.
insert into public.player_focus_history (player_id, category_id, note, changed_by, changed_at)
select player_id, category_id, trim(note), created_by, created_at
from public.player_focus_areas
where category_id is not null and nullif(trim(note), '') is not null;

create table public.planned_staff_absences (
  id uuid primary key default gen_random_uuid(),
  practice_id uuid not null references public.practices(id) on delete cascade,
  staff_id uuid not null references public.team_staff(id) on delete cascade,
  noted_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (practice_id, staff_id)
);
create index planned_staff_absences_staff_idx on public.planned_staff_absences (staff_id);

alter table public.planned_staff_absences enable row level security;
-- Same access as planned_absences: anyone on the practice may see and record.
create policy "planned_staff_absences_select_access" on public.planned_staff_absences
  for select using (public.can_access_practice(practice_id));
create policy "planned_staff_absences_insert_access" on public.planned_staff_absences
  for insert with check (
    public.can_access_practice(practice_id) and noted_by = auth.uid()
    and exists (select 1 from public.team_staff s join public.practices p on p.team_id = s.team_id
                where s.id = staff_id and p.id = practice_id)
  );
create policy "planned_staff_absences_delete_access" on public.planned_staff_absences
  for delete using (public.can_access_practice(practice_id));
revoke all on public.planned_staff_absences from anon, authenticated;
grant select, insert, delete on public.planned_staff_absences to authenticated;
