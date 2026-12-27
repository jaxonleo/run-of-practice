-- Self-serve account deletion (App Store guideline 5.1.1(v)).
--
-- The head coach decides what happens to each shared team (Jax, 2026-12-26):
-- hand it to another coach on that team, or delete it. A team with no other
-- coach goes with the account. Everything happens in one transaction, called
-- by the delete-account edge function with the service role; that function
-- cancels a Stripe subscription first.

-- 1. Two "who did this" columns blocked deleting a profile. Same nullable +
--    ON DELETE SET NULL pattern as every other actor column.
alter table public.planned_absences alter column noted_by drop not null;
alter table public.planned_absences drop constraint planned_absences_noted_by_fkey;
alter table public.planned_absences add constraint planned_absences_noted_by_fkey
  foreign key (noted_by) references public.profiles(id) on delete set null;

alter table public.session_scrimmage_boards alter column created_by drop not null;
alter table public.session_scrimmage_boards drop constraint session_scrimmage_boards_created_by_fkey;
alter table public.session_scrimmage_boards add constraint session_scrimmage_boards_created_by_fkey
  foreign key (created_by) references public.profiles(id) on delete set null;

-- 2. Deleting a team removes both ends of these links, but by different
--    cascade paths, and the check ran before the slower path had finished.
--    Deferrable lets the deletion check them once, at the end. INITIALLY
--    IMMEDIATE keeps every other statement exactly as it was.
alter table public.benchmark_assessments alter constraint benchmark_assessments_benchmark_id_fkey deferrable initially immediate;
alter table public.benchmark_assessments alter constraint benchmark_assessments_protocol_version_id_fkey deferrable initially immediate;
alter table public.benchmark_target_revisions alter constraint benchmark_target_revisions_protocol_version_id_fkey deferrable initially immediate;
alter table public.team_benchmarks alter constraint team_benchmarks_adopted_version_id_fkey deferrable initially immediate;
alter table public.practice_activities alter constraint practice_activities_template_activity_id_fkey deferrable initially immediate;
alter table public.practice_live_sessions alter constraint practice_live_sessions_current_practice_activity_id_fkey deferrable initially immediate;
alter table public.practice_series alter constraint practice_series_location_id_fkey deferrable initially immediate;
alter table public.practice_series alter constraint practice_series_sublocation_id_fkey deferrable initially immediate;
alter table public.practices alter constraint practices_series_id_fkey deferrable initially immediate;
alter table public.practices alter constraint practices_sublocation_id_fkey deferrable initially immediate;
alter table public.practices alter constraint practices_template_id_fkey deferrable initially immediate;
alter table public.session_attendance alter constraint session_attendance_marked_via_token_id_fkey deferrable initially immediate;
alter table public.session_attendance alter constraint session_attendance_player_id_fkey deferrable initially immediate;
alter table public.session_group_members alter constraint session_group_members_player_id_fkey deferrable initially immediate;
alter table public.session_groups alter constraint session_groups_practice_activity_id_fkey deferrable initially immediate;
alter table public.session_groups alter constraint session_groups_station_id_fkey deferrable initially immediate;
alter table public.session_scrimmage_boards alter constraint session_scrimmage_boards_practice_activity_id_fkey deferrable initially immediate;
alter table public.user_events alter constraint user_events_event_via_token_id_fkey deferrable initially immediate;

-- 3. Coaches who could take a team over: on the roster, with an account that
--    isn't deactivated.
create or replace function public._account_handover_coaches(p_user_id uuid, p_team_id uuid)
returns table (user_id uuid, name text, role text)
language sql stable security definer set search_path to 'public'
as $$
  select distinct on (ts.user_id) ts.user_id,
         trim(ts.first_name || ' ' || coalesce(ts.last_name, '')), ts.role
  from public.team_staff ts
  join public.profiles pr on pr.id = ts.user_id and pr.deactivated_at is null
  where ts.team_id = p_team_id and ts.archived_at is null and ts.user_id <> p_user_id
  order by ts.user_id, (ts.role = 'head_coach') desc, ts.created_at;
$$;

-- What the confirmation screen shows.
create or replace function public.get_account_deletion_summary()
returns jsonb
language plpgsql stable security definer set search_path to 'public'
as $$
declare
  v_me uuid := auth.uid();
begin
  if v_me is null then raise exception 'not authorized'; end if;
  return jsonb_build_object(
    'teams', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name,
        'players', (select count(*) from public.players p where p.team_id = t.id and p.archived_at is null),
        'practices', (select count(*) from public.practices p where p.team_id = t.id and p.archived_at is null),
        'coaches', coalesce((select jsonb_agg(jsonb_build_object('user_id', c.user_id, 'name', c.name, 'role', c.role) order by c.name)
                             from public._account_handover_coaches(v_me, t.id) c), '[]'::jsonb)
      ) order by t.name)
      from public.teams t
      where t.owner_user_id = v_me and t.organization_id is null and t.archived_at is null), '[]'::jsonb),
    'has_subscription', exists (
      select 1 from public.entitlement_plan_state s
      where s.subject_type = 'user' and s.user_id = v_me and s.stripe_subscription_id is not null)
  );
end;
$$;

-- 4. Every shared team needs a choice: another coach's user id, or 'delete'.
--    Called before the subscription is cancelled, and again by the deletion.
create or replace function public.check_account_deletion(p_user_id uuid, p_choices jsonb)
returns void
language plpgsql stable security definer set search_path to 'public'
as $$
declare
  t record;
  v_choice text;
begin
  if not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception 'account_not_found';
  end if;
  for t in select id from public.teams
           where owner_user_id = p_user_id and organization_id is null and archived_at is null loop
    v_choice := p_choices ->> t.id::text;
    if v_choice is null then
      if exists (select 1 from public._account_handover_coaches(p_user_id, t.id)) then
        raise exception 'team_choice_missing' using detail = t.id::text;
      end if;
    elsif v_choice <> 'delete' and not exists (
      select 1 from public._account_handover_coaches(p_user_id, t.id) c where c.user_id::text = v_choice) then
      raise exception 'team_choice_invalid' using detail = t.id::text;
    end if;
  end loop;
end;
$$;

-- 5. The leaving coach's places, equipment and own skill tags that a team
--    staying behind still uses become copies owned by that team's owner (or
--    its organization), so nobody else's practices lose anything.
create or replace function public._account_leave_team_things(
  p_user_id uuid, p_team_id uuid, p_heir uuid, p_org uuid)
returns void
language plpgsql security definer set search_path to 'public'
as $$
declare
  r record;
  s record;
  v_id uuid;
  v_sub uuid;
begin
  -- Goals keep counting drills that disappear with the library: the tags
  -- are written onto the activity (tag_snapshot is only read once the drill
  -- is gone).
  update public.practice_activities pa
    set tag_snapshot = (select array_agg(dt.skill_tag_id) from public.drill_tags dt where dt.activity_library_id = pa.library_activity_id)
    from public.practices p, public.activity_library al
    where p.id = pa.practice_id and p.team_id = p_team_id
      and al.id = pa.library_activity_id and al.owner_user_id = p_user_id and al.organization_id is null;
  update public.stations st
    set tag_snapshot = (select array_agg(dt.skill_tag_id) from public.drill_tags dt where dt.activity_library_id = st.library_activity_id)
    from public.station_blocks sb, public.practice_activities pa, public.practices p, public.activity_library al
    where sb.id = st.station_block_id and pa.id = sb.practice_activity_id and p.id = pa.practice_id and p.team_id = p_team_id
      and al.id = st.library_activity_id and al.owner_user_id = p_user_id and al.organization_id is null;

  -- A focus note belongs to the player; only its link to a personal tag goes.
  update public.player_focus_areas f set skill_tag_id = null
    from public.players p, public.skill_tags tg
    where p.id = f.player_id and p.team_id = p_team_id and tg.id = f.skill_tag_id and tg.owner_user_id = p_user_id;

  for r in
    select tg.* from public.skill_tags tg
    where tg.owner_user_id = p_user_id and (
      exists (select 1 from public.practice_activities pa join public.practices p on p.id = pa.practice_id
              where p.team_id = p_team_id and tg.id = any(pa.tag_snapshot))
      or exists (select 1 from public.stations st join public.station_blocks sb on sb.id = st.station_block_id
                 join public.practice_activities pa on pa.id = sb.practice_activity_id join public.practices p on p.id = pa.practice_id
                 where p.team_id = p_team_id and tg.id = any(st.tag_snapshot)))
  loop
    select id into v_id from public.skill_tags
      where category_id = r.category_id and lower(name) = lower(r.name) and archived_at is null
        and owner_user_id is not distinct from p_heir and organization_id is not distinct from p_org
      limit 1;
    if v_id is null then
      insert into public.skill_tags (category_id, scope, organization_id, owner_user_id, name)
      values (r.category_id, case when p_org is null then 'coach' else 'org' end, p_org, p_heir, r.name)
      returning id into v_id;
    end if;
    update public.practice_activities pa set tag_snapshot = array_replace(pa.tag_snapshot, r.id, v_id)
      from public.practices p where p.id = pa.practice_id and p.team_id = p_team_id and r.id = any(pa.tag_snapshot);
    update public.stations st set tag_snapshot = array_replace(st.tag_snapshot, r.id, v_id)
      from public.station_blocks sb, public.practice_activities pa, public.practices p
      where sb.id = st.station_block_id and pa.id = sb.practice_activity_id and p.id = pa.practice_id
        and p.team_id = p_team_id and r.id = any(st.tag_snapshot);
  end loop;

  for r in
    select l.* from public.locations l
    where l.owner_user_id = p_user_id and l.organization_id is null and (
      exists (select 1 from public.team_locations x where x.team_id = p_team_id and x.location_id = l.id)
      or exists (select 1 from public.practices x where x.team_id = p_team_id and (x.location_id = l.id
                 or x.sublocation_id in (select id from public.sublocations where location_id = l.id)))
      or exists (select 1 from public.practice_series x where x.team_id = p_team_id and (x.location_id = l.id
                 or x.sublocation_id in (select id from public.sublocations where location_id = l.id)))
      or exists (select 1 from public.practice_activities pa join public.practices p on p.id = pa.practice_id
                 where p.team_id = p_team_id and pa.sublocation_id in (select id from public.sublocations where location_id = l.id))
      or exists (select 1 from public.stations st join public.station_blocks sb on sb.id = st.station_block_id
                 join public.practice_activities pa on pa.id = sb.practice_activity_id join public.practices p on p.id = pa.practice_id
                 where p.team_id = p_team_id and st.sublocation_id in (select id from public.sublocations where location_id = l.id)))
  loop
    select id into v_id from public.locations
      where lower(name) = lower(r.name) and archived_at is null
        and owner_user_id is not distinct from p_heir and organization_id is not distinct from p_org
      limit 1;
    if v_id is null then
      insert into public.locations (organization_id, owner_user_id, name, address, archived_at, available_to_team_planners)
      values (p_org, p_heir, r.name, r.address, r.archived_at, r.available_to_team_planners) returning id into v_id;
    end if;
    for s in select * from public.sublocations where location_id = r.id loop
      select id into v_sub from public.sublocations
        where location_id = v_id and lower(name) = lower(s.name) and archived_at is not distinct from s.archived_at limit 1;
      if v_sub is null then
        insert into public.sublocations (location_id, name, archived_at) values (v_id, s.name, s.archived_at) returning id into v_sub;
      end if;
      update public.practices set sublocation_id = v_sub where team_id = p_team_id and sublocation_id = s.id;
      update public.practice_series set sublocation_id = v_sub where team_id = p_team_id and sublocation_id = s.id;
      update public.practice_activities pa set sublocation_id = v_sub
        from public.practices p where p.id = pa.practice_id and p.team_id = p_team_id and pa.sublocation_id = s.id;
      update public.stations st set sublocation_id = v_sub
        from public.station_blocks sb, public.practice_activities pa, public.practices p
        where sb.id = st.station_block_id and pa.id = sb.practice_activity_id and p.id = pa.practice_id
          and p.team_id = p_team_id and st.sublocation_id = s.id;
    end loop;
    update public.practices set location_id = v_id where team_id = p_team_id and location_id = r.id;
    update public.practice_series set location_id = v_id where team_id = p_team_id and location_id = r.id;
    insert into public.team_locations (team_id, location_id)
      select p_team_id, v_id where exists (select 1 from public.team_locations where team_id = p_team_id and location_id = r.id)
      on conflict (team_id, location_id) do nothing;
  end loop;

  for r in
    select a.* from public.assets a
    where a.owner_user_id = p_user_id and (
      exists (select 1 from public.practice_activity_equipment e join public.practice_activities pa on pa.id = e.practice_activity_id
              join public.practices p on p.id = pa.practice_id where p.team_id = p_team_id and e.asset_id = a.id)
      or exists (select 1 from public.station_equipment e join public.stations st on st.id = e.station_id
                 join public.station_blocks sb on sb.id = st.station_block_id
                 join public.practice_activities pa on pa.id = sb.practice_activity_id join public.practices p on p.id = pa.practice_id
                 where p.team_id = p_team_id and e.asset_id = a.id))
  loop
    select id into v_id from public.assets
      where lower(name) = lower(r.name) and type = r.type and sport is not distinct from r.sport and archived_at is null
        and owner_user_id is not distinct from p_heir and organization_id is not distinct from p_org
        and team_id is null and source_catalog_id is null
      limit 1;
    if v_id is null then
      insert into public.assets (organization_id, owner_user_id, sport, type, name, archived_at, acquired, available_to_team_planners)
      values (p_org, p_heir, r.sport, r.type, r.name, r.archived_at, r.acquired, r.available_to_team_planners) returning id into v_id;
    end if;
    insert into public.practice_activity_equipment (practice_activity_id, asset_id)
      select e.practice_activity_id, v_id from public.practice_activity_equipment e
      join public.practice_activities pa on pa.id = e.practice_activity_id join public.practices p on p.id = pa.practice_id
      where p.team_id = p_team_id and e.asset_id = r.id
      on conflict (practice_activity_id, asset_id) do nothing;
    insert into public.station_equipment (station_id, asset_id)
      select e.station_id, v_id from public.station_equipment e
      join public.stations st on st.id = e.station_id join public.station_blocks sb on sb.id = st.station_block_id
      join public.practice_activities pa on pa.id = sb.practice_activity_id join public.practices p on p.id = pa.practice_id
      where p.team_id = p_team_id and e.asset_id = r.id
      on conflict (station_id, asset_id) do nothing;
  end loop;

  -- A practice keeps its plan, not its link to a template that's going away.
  update public.practices p set template_id = null
    from public.templates t where t.id = p.template_id and p.team_id = p_team_id and t.owner_user_id = p_user_id;
  update public.practice_activities pa set template_activity_id = null
    from public.practices p, public.template_activities ta, public.templates t
    where p.id = pa.practice_id and p.team_id = p_team_id
      and ta.id = pa.template_activity_id and t.id = ta.template_id and t.owner_user_id = p_user_id;
end;
$$;

-- 6. The deletion.
create or replace function public.delete_account(p_user_id uuid, p_choices jsonb)
returns void
language plpgsql security definer set search_path to 'public'
as $$
declare
  t record;
  b record;
  v_heir uuid;
  v_email text;
begin
  -- One deletion at a time per account; a second tap finds nothing to do.
  perform 1 from public.profiles where id = p_user_id for update;
  perform public.check_account_deletion(p_user_id, p_choices);
  select lower(email) into v_email from public.profiles where id = p_user_id;
  set constraints all deferred;

  -- Hand over.
  for t in select id from public.teams
           where owner_user_id = p_user_id and organization_id is null and archived_at is null
             and coalesce(p_choices ->> id::text, 'delete') <> 'delete' loop
    v_heir := (p_choices ->> t.id::text)::uuid;
    update public.teams set owner_user_id = v_heir where id = t.id;
    update public.team_staff set role = 'head_coach' where team_id = t.id and user_id = v_heir and archived_at is null;
  end loop;

  -- Teams that go with the account. An event keeps its record without the
  -- helper link it came through.
  update public.user_events set event_via_token_id = null where event_via_token_id in (
    select k.id from public.session_access_tokens k join public.practice_live_sessions l on l.id = k.live_session_id
    join public.practices p on p.id = l.practice_id join public.teams tm on tm.id = p.team_id
    where tm.owner_user_id = p_user_id and tm.organization_id is null);
  delete from public.teams where owner_user_id = p_user_id and organization_id is null;

  -- Every other team this coach was on or left something in.
  for t in
    select tm.id, tm.organization_id, tm.owner_user_id from public.teams tm
    where exists (select 1 from public.team_staff ts where ts.team_id = tm.id and ts.user_id = p_user_id)
  loop
    perform public._account_leave_team_things(p_user_id, t.id,
      case when t.organization_id is null then t.owner_user_id end, t.organization_id);
    -- The head coach is told, without keeping the name.
    insert into public.team_departures (team_id, departed_name, role)
      select t.id, 'A coach who deleted their account', ts.role from public.team_staff ts
      where ts.team_id = t.id and ts.user_id = p_user_id and ts.archived_at is null limit 1;
  end loop;

  -- A benchmark another team records against moves to that team's owner with
  -- its results; the rest are deleted.
  for b in select id from public.benchmarks where owner_user_id = p_user_id loop
    select tm.id, tm.organization_id, tm.owner_user_id into t
      from public.teams tm
      where tm.id in (select team_id from public.team_benchmarks where benchmark_id = b.id
                      union select team_id from public.benchmark_assessments where benchmark_id = b.id)
      order by tm.created_at limit 1;
    if found then
      update public.benchmarks set organization_id = t.organization_id,
        owner_user_id = case when t.organization_id is null then t.owner_user_id end where id = b.id;
    else
      delete from public.benchmarks where id = b.id;
    end if;
  end loop;

  -- An organization nobody else is in, with no teams, has no one left to use it.
  delete from public.organizations o
    where exists (select 1 from public.org_staff s where s.organization_id = o.id and s.user_id = p_user_id)
      and not exists (select 1 from public.org_staff s where s.organization_id = o.id and s.user_id <> p_user_id and s.archived_at is null)
      and not exists (select 1 from public.teams tm where tm.organization_id = o.id);

  -- Rows that hold a name or email rather than a link.
  delete from public.team_departures where departed_user_id = p_user_id;
  delete from public.team_join_notices where joined_user_id = p_user_id;
  delete from public.feedback where user_id = p_user_id or lower(contact_email) = v_email;
  delete from public.partner_applications where user_id = p_user_id or lower(email) = v_email;
  delete from public.team_invites where lower(email) = v_email;
  delete from public.org_invites where lower(email) = v_email;
  delete from public.team_staff where user_id is null and lower(invite_email) = v_email;

  -- The sign-in, and through it the profile, library, places, equipment,
  -- templates, devices, reminders, and plan.
  delete from auth.users where id = p_user_id;
  set constraints all immediate;
end;
$$;

revoke all on function public._account_handover_coaches(uuid, uuid) from public, anon, authenticated;
revoke all on function public._account_leave_team_things(uuid, uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.check_account_deletion(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.delete_account(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.get_account_deletion_summary() from public, anon;
grant execute on function public.get_account_deletion_summary() to authenticated;
grant execute on function public.check_account_deletion(uuid, jsonb) to service_role;
grant execute on function public.delete_account(uuid, jsonb) to service_role;
