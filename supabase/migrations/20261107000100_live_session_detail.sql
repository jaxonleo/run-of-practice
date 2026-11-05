-- Phase 2 of the native iOS app, the richer live screen:
--
-- live_session_detail / live_control_detail: what the coach's live screen
-- shows beyond the clock, for the current activity only (it changes every
-- few minutes, the plan doesn't): who's here (and the roster's names, for
-- the token path, which can't read players), the current groups (a
-- drill's partners/groups, or a station block's "who started where"), and
-- each present player's focus-area notes that match the drill's skill
-- categories (the same rule as get_live_session_view's player_focus and
-- the printed plan). Signed-in coaches call the first; the phone's
-- practice-scoped control token the second.
--
-- live_session_start now also seeds a plain drill's partners/groups (the
-- website does this from Practice Setup): the plan's manual group
-- assignments minus absent players, else an even random split of the
-- present players, the same as assignGroups in constants.js.

create or replace function public.live_session_detail_core(p_session_id uuid)
returns jsonb
language sql
stable
security definer
set search_path to 'public'
as $$
  with ls as (
    select s.*, p.team_id from public.practice_live_sessions s
    join public.practices p on p.id = s.practice_id
    where s.id = p_session_id
  ),
  latest_att as (
    select distinct on (sa.player_id) sa.player_id, sa.status
    from public.session_attendance sa, ls
    where sa.session_id = ls.id
    order by sa.player_id, sa.created_at desc
  ),
  present as (
    select pl.id from public.players pl, ls
    where pl.team_id = ls.team_id and pl.archived_at is null
      and coalesce((select la.status from latest_att la where la.player_id = pl.id),
                   case when pl.id = any(ls.setup_present_player_ids) then 'present' else 'absent' end) = 'present'
  ),
  -- The activity or stations whose drills decide which focus notes apply.
  targets as (
    select pa.id as target_id, pa.library_activity_id as lib from public.practice_activities pa, ls
    where pa.id = ls.current_practice_activity_id and pa.type <> 'station_block'
    union all
    select st.id, st.library_activity_id from public.stations st
    join public.station_blocks sb on sb.id = st.station_block_id, ls
    where sb.practice_activity_id = ls.current_practice_activity_id and st.archived_at is null
  ),
  latest_groups as (
    select sg.* from public.session_groups sg, ls
    where sg.session_id = ls.id and sg.practice_activity_id = ls.current_practice_activity_id
      and sg.station_id is null
      and sg.created_at = (select max(created_at) from public.session_groups g2
                           where g2.session_id = ls.id and g2.practice_activity_id = ls.current_practice_activity_id
                             and g2.station_id is null)
  )
  select jsonb_build_object(
    'activity_id', (select current_practice_activity_id from ls),
    'present_ids', coalesce((select jsonb_agg(id) from present), '[]'::jsonb),
    'players', coalesce((
      select jsonb_object_agg(pl.id::text, jsonb_build_object(
        'first_name', pl.first_name, 'last_initial', left(pl.last_name, 1), 'jersey_number', pl.jersey_number))
      from public.players pl, ls where pl.team_id = ls.team_id and pl.archived_at is null
    ), '{}'::jsonb),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object(
        'group_number', g.group_number,
        'player_ids', coalesce((select jsonb_agg(m.player_id order by pl.first_name)
                                from public.session_group_members m
                                join public.players pl on pl.id = m.player_id
                                where m.group_id = g.id), '[]'::jsonb)
      ) order by g.group_number)
      from latest_groups g
    ), '[]'::jsonb),
    'focus', coalesce((
      select jsonb_object_agg(t.target_id::text, t.notes)
      from (
        select tg.target_id, jsonb_object_agg(pfa.player_id::text, pfa.notes) as notes
        from targets tg
        join lateral (
          select f.player_id, string_agg(f.note, ' · ' order by f.created_at) as notes
          from public.player_focus_areas f
          join present pr on pr.id = f.player_id
          where f.note is not null and f.note <> ''
            and f.category_id in (
              select distinct sk.category_id from public.drill_tags dt
              join public.skill_tags sk on sk.id = dt.skill_tag_id
              where dt.activity_library_id = tg.lib)
          group by f.player_id
        ) pfa on true
        where tg.lib is not null
        group by tg.target_id
      ) t
    ), '{}'::jsonb)
  )
$$;
revoke all on function public.live_session_detail_core(uuid) from public, anon, authenticated;

create or replace function public.live_session_detail(p_session_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not exists (select 1 from public.practice_live_sessions where id = p_session_id)
     or not public.can_coach_session(p_session_id) then
    raise exception 'live session not found' using errcode = '42501';
  end if;
  return public.live_session_detail_core(p_session_id);
end;
$$;
revoke all on function public.live_session_detail(uuid) from public, anon;
grant execute on function public.live_session_detail(uuid) to authenticated;

create or replace function public.live_control_detail(p_token uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_session uuid;
  v_user uuid;
begin
  select o_session_id, o_user_id into v_session, v_user from public.live_control_token_owner(p_token);
  return public.live_session_detail_core(v_session);
end;
$$;
revoke all on function public.live_control_detail(uuid) from public;
grant execute on function public.live_control_detail(uuid) to anon, authenticated;

-- A plain drill's partners/groups for today, unless it already has some.
create or replace function public.live_session_seed_drill_groups(p_session_id uuid, p_present uuid[], p_actor uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  a record;
  v_groups jsonb;
  v_shuffled uuid[];
  v_count int;
  v_n int;
  i int;
  v_gid uuid;
begin
  for a in
    select pa.id, pa.grouping, pa.num_groups, pa.group_assignments
    from public.practice_activities pa
    join public.practice_live_sessions ls on ls.practice_id = pa.practice_id
    where ls.id = p_session_id and pa.archived_at is null and pa.type = 'activity'
      and pa.grouping in ('partners', 'groups')
      and not exists (select 1 from public.session_groups sg
                      where sg.session_id = p_session_id and sg.practice_activity_id = pa.id and sg.station_id is null)
    order by pa.position
  loop
    if jsonb_typeof(a.group_assignments) = 'array'
       and exists (select 1 from jsonb_array_elements(a.group_assignments) g
                   where jsonb_typeof(g) = 'array' and jsonb_array_length(g) > 0) then
      select jsonb_agg(coalesce((select jsonb_agg(m) from jsonb_array_elements_text(g.value) m where m::uuid = any(p_present)),
                                '[]'::jsonb) order by g.ord)
        into v_groups
      from jsonb_array_elements(a.group_assignments) with ordinality g(value, ord)
      where jsonb_typeof(g.value) = 'array';
    else
      select coalesce(array_agg(x order by random()), '{}') into v_shuffled from unnest(p_present) x;
      v_count := coalesce(array_length(v_shuffled, 1), 0);
      continue when v_count = 0;
      v_groups := '[]'::jsonb;
      if a.grouping = 'partners' then
        for i in 0..((v_count - 1) / 2) loop
          v_groups := v_groups || jsonb_build_array(to_jsonb(v_shuffled[i * 2 + 1 : i * 2 + 2]));
        end loop;
      else
        v_n := greatest(coalesce(a.num_groups, 2), 1);
        for i in 1..least(v_n, v_count) loop
          v_groups := v_groups || jsonb_build_array(coalesce(
            (select jsonb_agg(v_shuffled[k] order by k) from generate_series(i, v_count, v_n) k), '[]'::jsonb));
        end loop;
      end if;
    end if;
    for i in 1..coalesce(jsonb_array_length(v_groups), 0) loop
      insert into public.session_groups (session_id, practice_activity_id, group_number, created_by)
      values (p_session_id, a.id, i, p_actor)
      returning id into v_gid;
      insert into public.session_group_members (group_id, player_id)
      select v_gid, m::uuid from jsonb_array_elements_text(v_groups -> (i - 1)) m;
    end loop;
  end loop;
end;
$$;
revoke all on function public.live_session_seed_drill_groups(uuid, uuid[], uuid) from public, anon, authenticated;

create or replace function public.live_session_start(
  p_session_id uuid,
  p_expected_version int,
  p_operation_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_uid uuid := auth.uid();
  v_ls public.practice_live_sessions;
  v_team uuid;
  v_first public.practice_activities;
  v_present uuid[];
  v_all uuid[];
  b record;
  v_st uuid[];
  v_assign jsonb;
  v_never boolean;
  v_shuffled uuid[];
  v_groups jsonb;
  v_n int;
  i int;
  v_gid uuid;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select * into v_ls from public.practice_live_sessions where id = p_session_id for update;
  if not found or not public.can_coach_session(p_session_id) then
    raise exception 'live session not found' using errcode = '42501';
  end if;
  if exists (select 1 from public.session_operations where session_id = p_session_id and operation_id = p_operation_id)
     or v_ls.setup_confirmed_at is not null then
    return jsonb_build_object('status', 'duplicate', 'session', to_jsonb(v_ls));
  end if;
  if v_ls.status <> 'active' then
    return jsonb_build_object('status', 'noop', 'session', to_jsonb(v_ls));
  end if;
  if v_ls.controller_user_id is distinct from v_uid then
    raise exception 'only the controlling coach can do that' using errcode = '42501';
  end if;
  if p_expected_version is not null and p_expected_version <> v_ls.version then
    return jsonb_build_object('status', 'stale', 'session', to_jsonb(v_ls));
  end if;

  select p.team_id into v_team from public.practices p where p.id = v_ls.practice_id;
  select coalesce(array_agg(pl.id), '{}') into v_all
    from public.players pl where pl.team_id = v_team and pl.archived_at is null;
  select coalesce(array_agg(x), '{}') into v_present
    from unnest(v_ls.setup_present_player_ids) x where x = any(v_all);

  select * into v_first from public.practice_activities
    where practice_id = v_ls.practice_id and archived_at is null
    order by position limit 1;

  update public.practice_live_sessions set
    current_practice_activity_id = v_first.id,
    current_rotation_number = 0,
    scrimmage_round_idx = 0,
    in_transition = false,
    in_block_intro = coalesce(v_first.type in ('station_block', 'scrimmage'), false),
    current_phase_started_at = now(),
    paused_at = null,
    total_paused_seconds = 0,
    setup_confirmed_at = now(),
    version = version + 1
  where id = p_session_id
  returning * into v_ls;

  insert into public.session_operations (session_id, operation_id, submitted_by, action_type)
  values (p_session_id, p_operation_id, v_uid, 'start_practice');

  insert into public.session_attendance (session_id, player_id, status, marked_by)
  select p_session_id, x, case when x = any(v_present) then 'present' else 'absent' end, v_uid
  from unnest(v_all) x;

  for b in
    select pa.id as activity_id, sb.id as block_id from public.practice_activities pa
    join public.station_blocks sb on sb.practice_activity_id = pa.id
    where pa.practice_id = v_ls.practice_id and pa.archived_at is null and pa.type = 'station_block'
    order by pa.position
  loop
    select coalesce(array_agg(s.id order by s.position), '{}'),
           coalesce(jsonb_agg(to_jsonb(s.assignments) order by s.position), '[]'::jsonb)
      into v_st, v_assign
    from public.stations s where s.station_block_id = b.block_id and s.archived_at is null;
    v_n := coalesce(array_length(v_st, 1), 0);
    continue when v_n = 0;
    v_never := not exists (select 1 from jsonb_array_elements(v_assign) a where jsonb_array_length(a) > 0);
    if v_never then
      select coalesce(array_agg(x order by random()), '{}') into v_shuffled from unnest(v_present) x;
      v_groups := '[]'::jsonb;
      for i in 1..v_n loop
        v_groups := v_groups || jsonb_build_array(coalesce(
          (select jsonb_agg(v_shuffled[k] order by k) from generate_series(i, coalesce(array_length(v_shuffled, 1), 0), v_n) k),
          '[]'::jsonb));
      end loop;
    else
      select jsonb_agg(coalesce((select jsonb_agg(m) from jsonb_array_elements_text(a.value) m where m::uuid = any(v_present)), '[]'::jsonb) order by a.ord)
        into v_groups
      from jsonb_array_elements(v_assign) with ordinality a(value, ord);
    end if;
    for i in 1..v_n loop
      insert into public.session_groups (session_id, practice_activity_id, group_number, created_by)
      values (p_session_id, b.activity_id, i, v_uid)
      returning id into v_gid;
      insert into public.session_group_members (group_id, player_id)
      select v_gid, m::uuid from jsonb_array_elements_text(v_groups -> (i - 1)) m;
    end loop;
  end loop;

  perform public.live_session_seed_drill_groups(p_session_id, v_present, v_uid);

  if v_first.id is not null and v_first.type <> 'station_block' then
    insert into public.session_activity_log (session_id, practice_activity_id, started_at, present_player_ids, logged_by)
    values (p_session_id, v_first.id, now(), v_present, v_uid);
  end if;

  return jsonb_build_object('status', 'ok', 'session', to_jsonb(v_ls));
end;
$$;
