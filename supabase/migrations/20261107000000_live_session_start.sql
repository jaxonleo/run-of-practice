-- Phase 2 of the native iOS app: "Run Practice" from Practice Setup as one
-- server call, so the app doesn't need the website's sequence of client
-- writes. live_session_start does what CommandScreen's handleAttConfirm
-- does, in one transaction:
--   * points the session at the first activity and starts its clock
--     (station blocks and scrimmages open on their intro screen), and marks
--     setup confirmed;
--   * records the start in session_operations (idempotent by operation id);
--   * writes the attendance snapshot (every team player, present or absent,
--     from the setup's present list);
--   * seeds each station block's "who starts where" groups the way
--     seedAllStationGroups does in "keep" mode: the plan's station
--     assignments minus absent players, or an even shuffle of the present
--     players when the block was never assigned;
--   * opens the activity log for the first activity unless it's a block.
--
-- Also: the 5-second timed-advance sweep and the alert enqueue now skip
-- sessions still in Practice Setup. A session in setup whose first activity
-- is a block or scrimmage has in_block_intro set, and the sweep would have
-- auto-started it (and the alert loop could warn about a clock nobody had
-- started).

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

  if v_first.id is not null and v_first.type <> 'station_block' then
    insert into public.session_activity_log (session_id, practice_activity_id, started_at, present_player_ids, logged_by)
    values (p_session_id, v_first.id, now(), v_present, v_uid);
  end if;

  return jsonb_build_object('status', 'ok', 'session', to_jsonb(v_ls));
end;
$$;

revoke all on function public.live_session_start(uuid, int, uuid) from public, anon;
grant execute on function public.live_session_start(uuid, int, uuid) to authenticated;

create or replace function public.live_session_run_timed_advances()
returns int
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  v_moved int := 0;
begin
  for r in
    select id, version, controller_user_id from public.practice_live_sessions
    where status = 'active' and paused_at is null and setup_confirmed_at is not null
      and (in_transition or in_block_intro)
  loop
    if (public.live_session_command_core(r.id, r.version, gen_random_uuid(), 'auto_advance', '{}'::jsonb,
          r.controller_user_id, false) ->> 'status') = 'ok' then
      v_moved := v_moved + 1;
    end if;
  end loop;
  return v_moved;
end;
$$;
revoke all on function public.live_session_run_timed_advances() from public, anon, authenticated;

create or replace function public.live_push_enqueue_due_alerts()
returns int
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  d jsonb;
  v_end timestamptz;
  v_secs int;
  v_cue text;
  v_due timestamptz;
  v_title text;
  v_sound text;
  v_count int := 0;
  v_added int;
begin
  for r in
    select distinct ls.id from public.practice_live_sessions ls
    join public.live_push_targets t on t.live_session_id = ls.id and t.disabled_at is null
    where ls.status = 'active' and ls.paused_at is null and ls.setup_confirmed_at is not null
  loop
    d := public.live_session_display(r.id);
    if d is null then continue; end if;
    v_secs := (d ->> 'phase_seconds')::int;
    v_end := (d ->> 'phase_end')::timestamptz;
    if v_secs <= 0 then continue; end if;
    foreach v_cue in array array['warning', 'time'] loop
      v_due := case v_cue when 'warning' then v_end - interval '120 seconds' else v_end end;
      continue when v_cue = 'warning' and not (v_secs > 150 and now() >= v_due and now() < v_end - interval '60 seconds');
      continue when v_cue = 'time' and not (now() >= v_due and now() < v_due + interval '30 seconds');
      v_title := case v_cue when 'warning' then 'Two minutes left' else 'Time' end;
      v_sound := case v_cue when 'warning' then 'beep.wav' else 'whistle.wav' end;

      -- Coaches with a Live Activity: an alerting update (Time also flips
      -- the clock to overtime, via live_activity_content_state).
      insert into public.live_push_outbox (target_id, push_type, payload, dedupe_key)
      select t.id, 'liveactivity',
             jsonb_build_object('aps', jsonb_build_object(
               'timestamp', floor(extract(epoch from now()))::bigint,
               'event', 'update',
               'content-state', public.live_activity_content_state(d),
               'alert', jsonb_build_object('title', v_title, 'body', d ->> 'title', 'sound', v_sound))),
             concat_ws('|', t.id, d ->> 'phase_key', v_cue, floor(extract(epoch from v_due))::bigint)
      from public.live_push_targets t
      where t.live_session_id = r.id and t.kind = 'live_activity' and t.disabled_at is null
      on conflict (dedupe_key) do nothing;
      get diagnostics v_added = row_count;
      v_count := v_count + v_added;

      -- Everyone else: the notification, as before.
      insert into public.live_push_outbox (target_id, push_type, payload, dedupe_key)
      select t.id, 'alert',
             jsonb_build_object('aps', jsonb_build_object(
               'alert', jsonb_build_object('title', v_title, 'body', d ->> 'title'),
               'sound', v_sound,
               'interruption-level', 'time-sensitive',
               'thread-id', r.id::text)),
             concat_ws('|', t.id, d ->> 'phase_key', v_cue, floor(extract(epoch from v_due))::bigint)
      from public.live_push_targets t
      where t.live_session_id = r.id and t.kind = 'alert' and t.disabled_at is null
        and not exists (
          select 1 from public.live_push_targets la
          where la.live_session_id = r.id and la.user_id = t.user_id and la.kind = 'live_activity' and la.disabled_at is null)
      on conflict (dedupe_key) do nothing;
      get diagnostics v_added = row_count;
      v_count := v_count + v_added;
    end loop;
  end loop;
  return v_count;
end;
$$;
