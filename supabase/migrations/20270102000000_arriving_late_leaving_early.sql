-- Players a coach knows will arrive late or leave early.
--
-- Kept beside planned_absences, not in it: everything that reads that table
-- (older apps included) takes a row to mean "won't be there".
-- set_planned_attendance writes both, so a player never holds two answers.

create table public.planned_partial_attendance (
  id uuid primary key default gen_random_uuid(),
  practice_id uuid not null references public.practices(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  kind text not null check (kind in ('late', 'early')),
  noted_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (practice_id, player_id)
);
create index planned_partial_attendance_player_idx on public.planned_partial_attendance (player_id);

alter table public.planned_partial_attendance enable row level security;
-- Same access as planned_absences: anyone on the practice may see and record.
create policy "planned_partial_attendance_select_access" on public.planned_partial_attendance
  for select using (public.can_access_practice(practice_id));
create policy "planned_partial_attendance_insert_access" on public.planned_partial_attendance
  for insert with check (
    public.can_access_practice(practice_id) and noted_by = auth.uid()
    and exists (select 1 from public.players pl join public.practices p on p.team_id = pl.team_id
                where pl.id = player_id and p.id = practice_id)
  );
create policy "planned_partial_attendance_delete_access" on public.planned_partial_attendance
  for delete using (public.can_access_practice(practice_id));
revoke all on public.planned_partial_attendance from anon, authenticated;
grant select, insert, delete on public.planned_partial_attendance to authenticated;

-- [{"practice_id", "player_id", "status": "coming" | "late" | "early" | "out"}]
-- All of it or none of it. Runs as the caller, so the policies above decide.
create function public.set_planned_attendance(p_changes jsonb) returns void
language plpgsql security invoker set search_path to 'public'
as $function$
declare c record;
begin
  for c in select * from jsonb_to_recordset(p_changes) as x(practice_id uuid, player_id uuid, status text) loop
    if c.status is null or c.status not in ('coming', 'late', 'early', 'out') then
      raise exception 'unknown status';
    end if;
    if not public.can_access_practice(c.practice_id) then
      raise exception 'not authorized' using errcode = '42501';
    end if;
    delete from public.planned_partial_attendance where practice_id = c.practice_id and player_id = c.player_id;
    if c.status = 'out' then
      insert into public.planned_absences (practice_id, player_id, noted_by)
      values (c.practice_id, c.player_id, auth.uid()) on conflict (practice_id, player_id) do nothing;
    else
      delete from public.planned_absences where practice_id = c.practice_id and player_id = c.player_id;
      if c.status in ('late', 'early') then
        insert into public.planned_partial_attendance (practice_id, player_id, kind, noted_by)
        values (c.practice_id, c.player_id, c.status, auth.uid());
      end if;
    end if;
  end loop;
end;
$function$;
revoke all on function public.set_planned_attendance(jsonb) from public, anon;
grant execute on function public.set_planned_attendance(jsonb) to authenticated;

-- Someone arriving late isn't there at the start, so they begin unmarked and
-- the coach marks them Here when they walk in. Otherwise unchanged from
-- 20261014000700.
CREATE OR REPLACE FUNCTION public.start_or_join_live_session(p_practice_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_team_id uuid;
  v_row public.practice_live_sessions;
  v_created boolean := false;
  v_first_activity_id uuid;
  v_first_is_block boolean;
  v_my_staff_id uuid;
  v_default_present uuid[];
begin
  select team_id into v_team_id from public.practices where id = p_practice_id;
  if v_team_id is null or not public.can_coach_team(v_team_id) then
    raise exception 'not authorized';
  end if;

  select id into v_my_staff_id from public.team_staff
    where team_id = v_team_id and user_id = auth.uid() and archived_at is null
    limit 1;

  select * into v_row from public.practice_live_sessions
    where practice_id = p_practice_id and status = 'active'
    order by created_at desc limit 1;

  if not found then
    if not public.team_is_plan_active(v_team_id) then
      perform public.raise_entitlement_limit('teams.personal_count', null, null);
    end if;

    select pa.id, (pa.type = 'station_block') into v_first_activity_id, v_first_is_block
      from public.practice_activities pa
      where pa.practice_id = p_practice_id and pa.archived_at is null
      order by pa.position asc limit 1;

    select coalesce(array_agg(p.id), '{}'::uuid[]) into v_default_present
      from public.players p
      where p.team_id = v_team_id and p.archived_at is null
        and not exists (
          select 1 from public.planned_absences pab
          where pab.practice_id = p_practice_id and pab.player_id = p.id
        )
        and not exists (
          select 1 from public.planned_partial_attendance ppa
          where ppa.practice_id = p_practice_id and ppa.player_id = p.id and ppa.kind = 'late'
        );

    begin
      insert into public.practice_live_sessions(
        practice_id, status, controller_user_id, version,
        current_practice_activity_id, current_rotation_number,
        in_transition, in_block_intro,
        current_phase_started_at, paused_at, total_paused_seconds,
        setup_present_player_ids, setup_present_coach_ids
      ) values (
        p_practice_id, 'active', auth.uid(), 1,
        v_first_activity_id, 0,
        false, coalesce(v_first_is_block, false),
        now(), null, 0,
        v_default_present, case when v_my_staff_id is not null then array[v_my_staff_id] else '{}'::uuid[] end
      )
      returning * into v_row;
      v_created := true;
    exception when unique_violation then
      select * into v_row from public.practice_live_sessions
        where practice_id = p_practice_id and status = 'active'
        order by created_at desc limit 1;
      v_created := false;
    end;
  end if;

  if not v_created and v_row.setup_confirmed_at is null and v_my_staff_id is not null
     and not (v_my_staff_id = any(v_row.setup_present_coach_ids)) then
    update public.practice_live_sessions
      set setup_present_coach_ids = array_append(setup_present_coach_ids, v_my_staff_id),
          version = version + 1
      where id = v_row.id
      returning * into v_row;
  end if;

  return jsonb_build_object('session', to_jsonb(v_row), 'created', v_created);
end;
$function$;
