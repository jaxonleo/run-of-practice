-- iOS app, locked-phone gaps. Two things the native app can't do from a
-- suspended phone:
--
-- 1. Timed moves. A finished station transition or block/scrimmage intro
--    only advanced when some open screen asked (auto_advance). With the coach's
--    phone locked and nothing else open it sat at 0:00. Now pg_cron sweeps
--    active sessions every 5 seconds and advances the ones that are due, using
--    the exact same rules (live_session_command_core) as every client.
--
-- 2. Sign-in expiry. The Apple Watch (and the phone's native live screen in
--    the background) borrowed the coach's Supabase access token, which lasts
--    an hour and is only refreshed while the web view runs. A practice-scoped
--    control token replaces it: created once by the signed-in coach when the
--    native live screen opens, good only for that one live session, for that
--    coach, for 12 hours (and useless once the session ends). The watch and
--    the native screen read and drive the session with it through
--    live_control_state / live_control_command, no JWT needed.
--
-- live_session_command (20261102000000) keeps its signature and behavior; its
-- body moves into live_session_command_core, which takes the acting user
-- explicitly so the token functions and the cron sweep can share it.

create or replace function public.live_session_command_core(
  p_session_id uuid,
  p_expected_version int,
  p_operation_id uuid,
  p_command text,
  p_args jsonb,
  p_actor uuid,
  p_require_controller boolean
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_uid uuid := p_actor;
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
  if p_command not in ('advance', 'go_back', 'jump_to', 'start_block', 'toggle_play', 'nudge', 'end', 'auto_advance') then
    raise exception 'unknown live session command: %', p_command using errcode = '22023';
  end if;

  select * into v_ls from public.practice_live_sessions where id = p_session_id for update;
  if not found then
    raise exception 'live session not found' using errcode = '42501';
  end if;

  -- Same rule as the practice_live_sessions_update_coach policy: only the
  -- controller drives the session (callers waive it for auto_advance, which
  -- the server re-checks against the clock anyway).
  if p_require_controller and v_ls.controller_user_id is distinct from v_uid then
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


-- The signed-in entry point (web live screen): same checks as before, then the
-- shared core.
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
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not exists (select 1 from public.practice_live_sessions where id = p_session_id)
     or not public.can_coach_session(p_session_id) then
    raise exception 'live session not found' using errcode = '42501';
  end if;
  return public.live_session_command_core(p_session_id, p_expected_version, p_operation_id, p_command,
    coalesce(p_args, '{}'::jsonb), auth.uid(), p_command <> 'auto_advance');
end;
$$;

-- can_coach_team for a given user rather than auth.uid() (the token and cron
-- paths have no JWT).
create or replace function public.can_coach_team_as(p_team_id uuid, p_user uuid)
returns boolean
language sql
security definer
stable
set search_path to 'public'
as $$
  select exists (
    select 1 from public.teams t
    where t.id = p_team_id
      and (
        t.owner_user_id = p_user
        or exists (
          select 1 from public.org_staff os
          where os.organization_id = t.organization_id and os.user_id = p_user
            and os.role in ('director', 'admin') and os.archived_at is null
        )
        or exists (
          select 1 from public.team_staff ts
          where ts.team_id = t.id and ts.user_id = p_user
            and ts.role in ('head_coach', 'assistant_coach') and ts.archived_at is null
        )
      )
  );
$$;

-- Practice-scoped control tokens. Their own table, RLS on with no policies:
-- only the security definer functions below ever read it, so no client (not
-- even another coach on the team) can list them.
create table public.live_control_tokens (
  id uuid primary key default gen_random_uuid(),
  live_session_id uuid not null references public.practice_live_sessions(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '12 hours',
  revoked_at timestamptz
);
create index live_control_tokens_session_idx on public.live_control_tokens (live_session_id);
alter table public.live_control_tokens enable row level security;
revoke all on table public.live_control_tokens from anon, authenticated;

create or replace function public.create_live_control_token(p_session_id uuid)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_token uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not exists (select 1 from public.practice_live_sessions where id = p_session_id and status = 'active')
     or not public.can_coach_session(p_session_id) then
    raise exception 'live session not found' using errcode = '42501';
  end if;
  insert into public.live_control_tokens (live_session_id, user_id)
  values (p_session_id, auth.uid())
  returning id into v_token;
  return v_token;
end;
$$;

-- The token's session and coach, or an error when it's unknown, expired,
-- revoked, or its coach no longer coaches the team.
create or replace function public.live_control_token_owner(p_token uuid, out o_session_id uuid, out o_user_id uuid)
language plpgsql
stable
security definer
set search_path to 'public'
as $$
begin
  select t.live_session_id, t.user_id into o_session_id, o_user_id
  from public.live_control_tokens t
  join public.practice_live_sessions ls on ls.id = t.live_session_id
  join public.practices p on p.id = ls.practice_id
  where t.id = p_token and t.revoked_at is null and t.expires_at > now()
    and public.can_coach_team_as(p.team_id, t.user_id);
  if o_session_id is null then
    raise exception 'invalid control token' using errcode = '42501';
  end if;
end;
$$;

-- Everything a native live screen shows, in one call: the session row, the
-- team name, and the live plan in the same shape as the PostgREST select the
-- iOS code decodes (PlanActivity in ios/App/Shared/LiveAPI.swift).
create or replace function public.live_control_state(p_token uuid)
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
  return (
    select jsonb_build_object(
      'session', to_jsonb(ls),
      'team_name', tm.name,
      'activities', coalesce((
        select jsonb_agg(jsonb_build_object(
          'id', pa.id, 'position', pa.position, 'type', pa.type, 'name', pa.name,
          'duration_minutes', pa.duration_minutes, 'description', pa.description,
          'coaching_points', pa.coaching_points, 'helper_name', pa.helper_name,
          'scrimmage_config', pa.scrimmage_config, 'scrimmage_rounds', pa.scrimmage_rounds,
          'sublocations', case when sl.id is null then null else jsonb_build_object('name', sl.name) end,
          'coach', case when ts.id is null then null else jsonb_build_object('first_name', ts.first_name, 'last_name', ts.last_name) end,
          'station_blocks', case when sb.id is null then null else jsonb_build_object(
            'rotate', sb.rotate,
            'station_duration_seconds', sb.station_duration_seconds,
            'transition_duration_seconds', sb.transition_duration_seconds,
            'stations', coalesce((
              select jsonb_agg(jsonb_build_object(
                'id', s.id, 'position', s.position, 'name', s.name, 'description', s.description,
                'coaching_points', s.coaching_points, 'helper_name', s.helper_name,
                'group_label', s.group_label, 'archived_at', s.archived_at,
                'coach', case when sts.id is null then null else jsonb_build_object('first_name', sts.first_name, 'last_name', sts.last_name) end,
                'sublocations', case when ssl.id is null then null else jsonb_build_object('name', ssl.name) end
              ) order by s.position)
              from public.stations s
              left join public.team_staff sts on sts.id = s.team_staff_id
              left join public.sublocations ssl on ssl.id = s.sublocation_id
              where s.station_block_id = sb.id and s.archived_at is null
            ), '[]'::jsonb)
          ) end
        ) order by pa.position)
        from public.practice_activities pa
        left join public.sublocations sl on sl.id = pa.sublocation_id
        left join public.team_staff ts on ts.id = pa.team_staff_id
        left join public.station_blocks sb on sb.practice_activity_id = pa.id
        where pa.practice_id = ls.practice_id and pa.archived_at is null
      ), '[]'::jsonb)
    )
    from public.practice_live_sessions ls
    join public.practices p on p.id = ls.practice_id
    join public.teams tm on tm.id = p.team_id
    where ls.id = v_session
  );
end;
$$;

-- live_session_command for a control token: acts as the token's coach, with
-- the same controller rule as the signed-in path.
create or replace function public.live_control_command(
  p_token uuid,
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
  v_session uuid;
  v_user uuid;
begin
  select o_session_id, o_user_id into v_session, v_user from public.live_control_token_owner(p_token);
  return public.live_session_command_core(v_session, p_expected_version, p_operation_id, p_command,
    coalesce(p_args, '{}'::jsonb), v_user, p_command <> 'auto_advance');
end;
$$;

-- The cron sweep: advance every running session whose transition or intro
-- has run out. live_session_command_core re-checks the timing ('not_due'
-- otherwise) and the version, so racing an open screen that asked first is
-- harmless. Logged under the session's controller, like the client path.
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
    where status = 'active' and paused_at is null and (in_transition or in_block_intro)
  loop
    if (public.live_session_command_core(r.id, r.version, gen_random_uuid(), 'auto_advance', '{}'::jsonb,
          r.controller_user_id, false) ->> 'status') = 'ok' then
      v_moved := v_moved + 1;
    end if;
  end loop;
  return v_moved;
end;
$$;

revoke all on function public.live_session_command_core(uuid, int, uuid, text, jsonb, uuid, boolean) from public, anon, authenticated;
revoke all on function public.can_coach_team_as(uuid, uuid) from public, anon, authenticated;
revoke all on function public.live_control_token_owner(uuid) from public, anon, authenticated;
revoke all on function public.live_session_run_timed_advances() from public, anon, authenticated;
revoke all on function public.create_live_control_token(uuid) from public, anon;
grant execute on function public.create_live_control_token(uuid) to authenticated;
-- The watch calls these with only the anon key; the token is the credential.
revoke all on function public.live_control_state(uuid) from public;
revoke all on function public.live_control_command(uuid, int, uuid, text, jsonb) from public;
grant execute on function public.live_control_state(uuid) to anon, authenticated;
grant execute on function public.live_control_command(uuid, int, uuid, text, jsonb) to anon, authenticated;

-- Every 5 seconds (pg_cron 1.5+ second schedules). cron.schedule with a name
-- replaces an existing job of that name, so re-running this is safe. The
-- history table would otherwise grow by ~17k rows a day: keep one day.
create extension if not exists pg_cron;
select cron.schedule('live-session-timed-advances', '5 seconds', $cron$select public.live_session_run_timed_advances()$cron$);
select cron.schedule('purge-cron-run-history', '17 4 * * *', $cron$delete from cron.job_run_details where end_time < now() - interval '1 day'$cron$);
