-- iOS app groundwork: one server-side entry point for every live-practice
-- control action, so the web live screen (CommandScreen.jsx), the native
-- iPhone live screen and the Apple Watch all share the exact same rules for
-- what Next / Back / jump / pause / +-1m / end actually do. Before this,
-- those rules lived only in CommandScreen.jsx's advance()/goBack()/jumpTo()
-- and every client wrote practice_live_sessions directly.
--
-- Mirrors CommandScreen.jsx's client logic as of 2026-11-02, with two
-- deliberate differences:
--   * Activity-log bookkeeping (close the open session_activity_log row,
--     open the next one with the present players) happens here, in the same
--     transaction as the session write, instead of as separate client
--     round trips that could interleave.
--   * Leaving a scrimmage's intro screen no longer closes the scrimmage's
--     log row. The client opened one row on entry ("one leaf execution
--     unit") and then closed it 45 seconds later when the intro ended, so
--     Planned vs Actual only ever saw the intro.
--
-- New: 'auto_advance'. A station transition or block/scrimmage intro moves
-- itself forward once its timer reaches zero. That used to run only in the
-- controller's own open browser tab; here the server checks the timing, so
-- any coach on the team (or a native client) can safely ask for it and the
-- server refuses until it's actually due.
--
-- Concurrency: the row is locked FOR UPDATE, p_expected_version must match
-- (same optimistic check as updateLiveSession), and p_operation_id is
-- recorded in session_operations, whose (session_id, operation_id) unique
-- key makes a retried command (a watch tap re-sent after a dropped
-- connection) a no-op instead of a second advance.
--
-- Returns {status, session}: status is one of ok | stale | duplicate |
-- noop | not_due, and session is always the current row, so a client never
-- needs a second round trip to reconcile.

create or replace function public.live_session_command(
  p_session_id uuid,
  p_expected_version int,
  p_operation_id uuid,
  p_command text,
  p_args jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_uid uuid := auth.uid();
  v_ls public.practice_live_sessions;
  v_acts uuid[];
  v_idx int;
  v_cur public.practice_activities;
  v_is_block boolean := false;
  v_is_scrim boolean := false;
  v_rotate boolean := true;
  v_stations uuid[];
  v_n int := 0;
  v_trans_secs int := 120;
  v_station_secs int := 600;
  v_scrim_count int := 0;
  v_st_idx int;
  v_scrim_idx int;
  v_elapsed numeric;
  v_phase_secs int;
  v_target public.practice_activities;
  v_step text;
  v_new_rot int;
  v_status text := 'ok';
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if p_command not in ('advance', 'go_back', 'jump_to', 'start_block', 'toggle_play', 'nudge', 'end', 'auto_advance') then
    raise exception 'unknown live session command: %', p_command using errcode = '22023';
  end if;

  select * into v_ls from public.practice_live_sessions where id = p_session_id for update;
  if not found or not public.can_coach_session(p_session_id) then
    raise exception 'live session not found' using errcode = '42501';
  end if;

  -- Same rule as the practice_live_sessions_update_coach policy: only the
  -- controller drives the session. auto_advance is the exception, since the
  -- server itself decides whether it's due.
  if p_command <> 'auto_advance' and v_ls.controller_user_id is distinct from v_uid then
    raise exception 'only the controlling coach can do that' using errcode = '42501';
  end if;

  if exists (select 1 from public.session_operations where session_id = p_session_id and operation_id = p_operation_id) then
    return jsonb_build_object('status', 'duplicate', 'session', to_jsonb(v_ls));
  end if;
  if v_ls.status <> 'active' then
    return jsonb_build_object('status', 'noop', 'session', to_jsonb(v_ls));
  end if;
  if p_expected_version is not null and p_expected_version <> v_ls.version then
    return jsonb_build_object('status', 'stale', 'session', to_jsonb(v_ls));
  end if;

  -- The plan as CommandScreen sees it (liveActs): live activities in order.
  select coalesce(array_agg(pa.id order by pa.position), '{}') into v_acts
  from public.practice_activities pa
  where pa.practice_id = v_ls.practice_id and pa.archived_at is null;

  v_idx := coalesce(array_position(v_acts, v_ls.current_practice_activity_id), 1);
  select * into v_cur from public.practice_activities where id = v_acts[v_idx];

  if found then
    v_is_block := v_cur.type = 'station_block';
    v_is_scrim := v_cur.type = 'scrimmage';
  elsif p_command in ('advance', 'go_back', 'start_block', 'auto_advance') then
    -- Nothing to move through (CommandScreen: `if(!session||!cur)return`).
    return jsonb_build_object('status', 'noop', 'session', to_jsonb(v_ls));
  end if;

  if v_is_block then
    -- Same defaults and minute rounding as fetchPracticesFull's
    -- stationDuration/transitionDuration.
    select coalesce(sb.rotate, true),
           round(coalesce(nullif(sb.transition_duration_seconds, 0), 120) / 60.0)::int * 60,
           round(coalesce(nullif(sb.station_duration_seconds, 0), 600) / 60.0)::int * 60,
           coalesce((select array_agg(s.id order by s.position) from public.stations s
                     where s.station_block_id = sb.id and s.archived_at is null), '{}')
      into v_rotate, v_trans_secs, v_station_secs, v_stations
    from public.station_blocks sb where sb.practice_activity_id = v_cur.id;
    v_n := coalesce(array_length(v_stations, 1), 0);
  end if;

  if v_is_scrim then
    select coalesce(
      (select jsonb_array_length(ssb.rounds) from public.session_scrimmage_boards ssb
       where ssb.live_session_id = v_ls.id and ssb.practice_activity_id = v_cur.id
       order by ssb.created_at desc limit 1),
      case when jsonb_typeof(v_cur.scrimmage_rounds) = 'array' then jsonb_array_length(v_cur.scrimmage_rounds) end,
      (v_cur.scrimmage_config ->> 'rounds')::int,
      0) into v_scrim_count;
  end if;

  v_st_idx := coalesce(v_ls.current_rotation_number, 0);
  v_scrim_idx := coalesce(v_ls.scrimmage_round_idx, 0);

  -- Decide what this command does. v_step is one of:
  --   phase:<...>  a phase change (timer restarts) -- see the apply block
  --   scrim        a scrimmage round step (block timer keeps running)
  --   end          finish the practice
  --   noop
  if p_command = 'toggle_play' then
    if v_ls.paused_at is not null then
      update public.practice_live_sessions
        set total_paused_seconds = total_paused_seconds + floor(extract(epoch from (now() - paused_at)))::int,
            paused_at = null, version = version + 1
        where id = v_ls.id returning * into v_ls;
    else
      update public.practice_live_sessions
        set paused_at = now(), version = version + 1
        where id = v_ls.id returning * into v_ls;
    end if;
    v_step := 'done';

  elsif p_command = 'nudge' then
    -- +1m is delta -60 and -1m is delta 60, as in nudge(): extra time is
    -- stored as extra paused seconds, so elapsed may go negative.
    update public.practice_live_sessions
      set total_paused_seconds = total_paused_seconds - coalesce((p_args ->> 'delta_seconds')::int, 0),
          version = version + 1
      where id = v_ls.id returning * into v_ls;
    v_step := 'done';

  elsif p_command = 'end' then
    if coalesce(p_args ->> 'status', '') not in ('completed', 'abandoned') then
      raise exception 'end needs status completed or abandoned' using errcode = '22023';
    end if;
    v_step := 'end';

  elsif p_command = 'jump_to' then
    select * into v_target from public.practice_activities
      where id = (p_args ->> 'activity_id')::uuid and practice_id = v_ls.practice_id and archived_at is null;
    if not found then
      raise exception 'activity is not part of this practice' using errcode = '22023';
    end if;
    v_step := 'enter';

  elsif p_command = 'go_back' then
    if v_is_block and v_ls.in_transition then
      v_step := 'rotation'; v_new_rot := v_st_idx;
    elsif v_is_block and v_st_idx > 0 then
      v_step := 'rotation'; v_new_rot := v_st_idx - 1;
    elsif v_is_scrim and not v_ls.in_block_intro and v_scrim_idx > 0 then
      v_step := 'scrim'; v_new_rot := v_scrim_idx - 1;
    elsif v_idx > 1 then
      select * into v_target from public.practice_activities where id = v_acts[v_idx - 1];
      v_step := 'enter';
    else
      v_step := 'noop';
    end if;

  else
    -- advance, start_block, auto_advance
    if p_command = 'start_block' and not (v_is_block and v_ls.in_block_intro) then
      v_step := 'noop';
    elsif p_command = 'auto_advance' then
      v_phase_secs := case
        when v_is_scrim and v_ls.in_block_intro then 45
        when v_is_block and v_ls.in_block_intro then coalesce(nullif(v_trans_secs, 0), 120)
        when v_is_block and v_rotate and v_ls.in_transition then v_trans_secs
        else null end;
      v_elapsed := extract(epoch from (coalesce(v_ls.paused_at, now()) - v_ls.current_phase_started_at)) - v_ls.total_paused_seconds;
      if v_phase_secs is null or v_phase_secs <= 0 or v_ls.paused_at is not null or v_elapsed < v_phase_secs then
        return jsonb_build_object('status', 'not_due', 'session', to_jsonb(v_ls));
      end if;
    end if;

    if v_step is null then
      if v_is_block and v_ls.in_block_intro then
        v_step := 'block_start';
      elsif v_is_block and v_rotate and not v_ls.in_transition and v_trans_secs > 0 and v_st_idx < v_n - 1 then
        v_step := 'transition';
      elsif v_is_block and v_rotate and v_st_idx < v_n - 1 then
        v_step := 'rotation'; v_new_rot := v_st_idx + 1;
      elsif v_is_scrim and v_ls.in_block_intro then
        v_step := 'scrim_start';
      elsif v_is_scrim and v_scrim_idx < v_scrim_count - 1 then
        v_step := 'scrim'; v_new_rot := v_scrim_idx + 1;
      elsif v_idx < coalesce(array_length(v_acts, 1), 0) then
        select * into v_target from public.practice_activities where id = v_acts[v_idx + 1];
        v_step := 'enter';
      else
        v_step := 'end';
        p_args := jsonb_build_object('status', 'completed');
      end if;
    end if;
  end if;

  -- Close the open activity-log row on every phase change and on end. A row
  -- open under 3 seconds is dropped instead (CommandScreen's MIN_LOG_MS), so
  -- skimming through activities doesn't leave zero-length entries. Leaving a
  -- scrimmage intro keeps its row open (see header).
  if v_step in ('block_start', 'transition', 'rotation', 'enter', 'end') then
    delete from public.session_activity_log
      where session_id = v_ls.id and ended_at is null and started_at > now() - interval '3 seconds';
    update public.session_activity_log
      set ended_at = now()
      where session_id = v_ls.id and ended_at is null;
  end if;

  if v_step = 'end' then
    update public.practice_live_sessions
      set status = p_args ->> 'status', ended_at = now(), paused_at = null, version = version + 1
      where id = v_ls.id returning * into v_ls;

  elsif v_step = 'scrim' then
    update public.practice_live_sessions
      set scrimmage_round_idx = v_new_rot, version = version + 1
      where id = v_ls.id returning * into v_ls;

  elsif v_step in ('block_start', 'transition', 'rotation', 'scrim_start', 'enter') then
    update public.practice_live_sessions set
      current_practice_activity_id = case when v_step = 'enter' then v_target.id else current_practice_activity_id end,
      current_rotation_number = case
        when v_step = 'rotation' then v_new_rot
        when v_step in ('block_start', 'enter') then 0
        else current_rotation_number end,
      scrimmage_round_idx = case when v_step = 'enter' then 0 else scrimmage_round_idx end,
      in_transition = (v_step = 'transition'),
      in_block_intro = case
        when v_step = 'enter' then v_target.type in ('station_block', 'scrimmage')
        when v_step = 'transition' then in_block_intro
        else false end,
      current_phase_started_at = now(),
      paused_at = null,
      total_paused_seconds = 0,
      version = version + 1
    where id = v_ls.id returning * into v_ls;

    -- Open the next log row: a regular activity or scrimmage on entry, or a
    -- station block's current station (whole block when it doesn't rotate).
    -- Nothing while in a transition, or on entering a block's intro.
    if v_step = 'enter' and v_target.type <> 'station_block' then
      insert into public.session_activity_log (session_id, practice_activity_id, started_at, present_player_ids, logged_by)
      values (v_ls.id, v_target.id, now(), public.live_session_present_player_ids(v_ls.id), v_uid);
    elsif v_step in ('block_start', 'rotation') then
      insert into public.session_activity_log (session_id, practice_activity_id, station_id, started_at, present_player_ids, logged_by)
      values (v_ls.id,
              case when v_rotate then null else v_cur.id end,
              case when v_rotate then v_stations[coalesce(v_new_rot, 0) + 1] else null end,
              now(), public.live_session_present_player_ids(v_ls.id), v_uid);
    end if;

  elsif v_step = 'noop' then
    v_status := 'noop';
  end if;

  if v_status = 'ok' then
    insert into public.session_operations (session_id, operation_id, submitted_by, action_type)
    values (v_ls.id, p_operation_id, v_uid, p_command)
    on conflict (session_id, operation_id) do nothing;
  end if;

  return jsonb_build_object('status', v_status, 'session', to_jsonb(v_ls));
end;
$$;

-- Players whose latest attendance mark in this session is 'present' (the
-- same "latest batch wins" reading fetchLatestAttendance does).
create or replace function public.live_session_present_player_ids(p_session_id uuid)
returns uuid[]
language sql
stable
security definer
set search_path to 'public'
as $$
  select coalesce(array_agg(player_id order by player_id), '{}')
  from (
    select distinct on (sa.player_id) sa.player_id, sa.status
    from public.session_attendance sa
    where sa.session_id = p_session_id
    order by sa.player_id, sa.created_at desc
  ) latest
  where latest.status = 'present';
$$;

revoke all on function public.live_session_command(uuid, int, uuid, text, jsonb) from public, anon;
grant execute on function public.live_session_command(uuid, int, uuid, text, jsonb) to authenticated;
revoke all on function public.live_session_present_player_ids(uuid) from public, anon, authenticated;
