-- live_session_detail: also the scrimmage board and the benchmarks to record
-- for the current activity, for the native live screen.
--
-- scrimmage: { config, source, rounds } for a scrimmage activity. rounds is the
--   session's own board (session_scrimmage_boards, latest wins) or else the
--   plan's scrimmage_rounds, the same precedence as CommandScreen. Each cell
--   comes back as a display name ("#7 Alex", a coach's name, a helper's name)
--   or null for an open slot, so the app never needs the staff list.
-- benchmarks: one entry per benchmark activity / benchmark station, with the
--   occurrence key BenchmarkLivePanel uses, so a phone and the website
--   recording the same station land on the same assessment.
-- team_id: what resolve_benchmark_assessment needs alongside them.

create or replace function public.live_scrimmage_assignee(p_cell jsonb, p_team_id uuid)
returns text
language sql
stable
security definer
set search_path to 'public'
as $$
  select case
    when p_cell is null or jsonb_typeof(p_cell) <> 'object' then null
    when p_cell ? 'player_id' and nullif(p_cell ->> 'player_id', '') is not null then coalesce((
      select case when nullif(pl.jersey_number::text, '') is not null then '#' || pl.jersey_number || ' ' else '' end
             || coalesce(pl.first_name, 'Player')
      from public.players pl where pl.id = (p_cell ->> 'player_id')::uuid and pl.team_id = p_team_id), 'Player')
    when p_cell ? 'team_staff_id' and nullif(p_cell ->> 'team_staff_id', '') is not null then coalesce((
      select nullif(trim(coalesce(ts.first_name, '') || ' ' || coalesce(ts.last_name, '')), '')
      from public.team_staff ts where ts.id = (p_cell ->> 'team_staff_id')::uuid and ts.team_id = p_team_id), 'Coach')
    else nullif(p_cell ->> 'helper_name', '')
  end
$$;

revoke all on function public.live_scrimmage_assignee(jsonb, uuid) from public, anon, authenticated;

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
  ),
  scrim as (
    select pa.id, pa.scrimmage_config as cfg,
           case when b.rounds is not null then 'session' else 'plan' end as source,
           coalesce(b.rounds, pa.scrimmage_rounds) as rounds
    from public.practice_activities pa
    cross join ls
    left join lateral (
      select sb.rounds from public.session_scrimmage_boards sb
      where sb.live_session_id = ls.id and sb.practice_activity_id = pa.id
      order by sb.created_at desc limit 1
    ) b on true
    where pa.id = ls.current_practice_activity_id and pa.type = 'scrimmage'
  ),
  bench as (
    select pa.id as target_id, null::uuid as station_id, pa.benchmark_id, pa.benchmark_version_id as version_id,
           'pa:' || pa.id as occurrence_key, 0 as pos
    from public.practice_activities pa, ls
    where pa.id = ls.current_practice_activity_id and pa.type <> 'station_block' and pa.benchmark_id is not null
    union all
    select st.id, st.id, st.benchmark_id, st.benchmark_version_id,
           case when st.benchmark_shared_occurrence
                then 'sb:' || st.station_block_id || ':' || coalesce(st.benchmark_version_id::text, 'null')
                else 'st:' || st.id end,
           st.position + 1
    from public.stations st
    join public.station_blocks sb on sb.id = st.station_block_id, ls
    where sb.practice_activity_id = ls.current_practice_activity_id and st.archived_at is null and st.benchmark_id is not null
  )
  select jsonb_build_object(
    'activity_id', (select current_practice_activity_id from ls),
    'team_id', (select team_id from ls),
    'present_ids', coalesce((select jsonb_agg(id) from present), '[]'::jsonb),
    'statuses', coalesce((select jsonb_object_agg(player_id::text, status) from latest_att), '{}'::jsonb),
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
    ), '{}'::jsonb),
    'scrimmage', (
      select jsonb_build_object(
        'config', coalesce(s.cfg, '{}'::jsonb),
        'source', s.source,
        'rounds', case when jsonb_typeof(s.rounds) = 'array' then coalesce((
          select jsonb_agg(jsonb_build_object(
            'slots', coalesce((
              select jsonb_object_agg(e.key, public.live_scrimmage_assignee(e.value, ls.team_id))
              from jsonb_each(case when jsonb_typeof(rd -> 'slots') = 'object' then rd -> 'slots' else '{}'::jsonb end) e
            ), '{}'::jsonb),
            'coach_roles', coalesce((
              select jsonb_object_agg(e.key, public.live_scrimmage_assignee(e.value, ls.team_id))
              from jsonb_each(case when jsonb_typeof(rd -> 'coachRoles') = 'object' then rd -> 'coachRoles' else '{}'::jsonb end) e
            ), '{}'::jsonb)
          ) order by r.ord)
          from jsonb_array_elements(s.rounds) with ordinality r(rd, ord)
        ), '[]'::jsonb) else '[]'::jsonb end
      )
      from scrim s, ls
    ),
    'benchmarks', coalesce((
      select jsonb_agg(jsonb_build_object(
        'target_id', b.target_id, 'station_id', b.station_id, 'benchmark_id', b.benchmark_id,
        'version_id', b.version_id, 'occurrence_key', b.occurrence_key,
        'title', (select bm.title from public.benchmarks bm where bm.id = b.benchmark_id)
      ) order by b.pos)
      from bench b
    ), '[]'::jsonb)
  )
$$;
