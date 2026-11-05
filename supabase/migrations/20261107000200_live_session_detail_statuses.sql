-- live_session_detail: also each player's latest attendance status
-- (present / absent / left_early), for the native live screen's
-- mid-practice attendance sheet. Players with no row yet are only in
-- present_ids (from Practice Setup), as before.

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
    ), '{}'::jsonb)
  )
$$;
