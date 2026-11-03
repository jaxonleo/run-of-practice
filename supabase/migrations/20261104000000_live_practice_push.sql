-- iOS app: server-sent live-practice alerts and Live Activity updates.
--
-- Until now a locked iPhone scheduled its "Two minutes left" / "Time" alerts
-- itself, at the moment it locked. Anything another coach did afterwards
-- (+-1m, pause, Next, Back, jump) left those alerts wrong, and the lock-screen
-- Live Activity froze until the app ran again. Now the server decides:
--
--   * Devices register a push target for the live session they're showing
--     (live_control_register_push, with the practice control token): an APNs
--     device token for alerts, and the Live Activity's own push token.
--   * Every 5 seconds the existing pg_cron sweep (20261103000000) first queues
--     any alert that is due right now, computed from the live row as it is at
--     that moment, then runs the timed advances. Each alert is keyed by phase
--     and due time, so it goes out once; a +1m moves the due time and the
--     alert goes out again at the new, correct moment.
--   * Every change to a session queues a Live Activity update (or end) with
--     the new lock-screen state.
--   * The send-live-push Edge Function drains the queue to APNs. Without APNs
--     credentials it marks rows 'apns_not_configured' and the iPhone keeps
--     its own scheduled alerts (it only drops them once a push target is
--     registered, which needs a signed build).
--
-- live_session_display() is the SQL twin of LivePlan.swift's labels (phase
-- label, title, up next, phase end). Keep the two in step.

create table public.live_push_targets (
  id uuid primary key default gen_random_uuid(),
  live_session_id uuid not null references public.practice_live_sessions(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('alert', 'live_activity')),
  device_token text not null check (device_token ~ '^[0-9a-f]+$' and length(device_token) between 32 and 400),
  environment text not null check (environment in ('sandbox', 'production')),
  created_at timestamptz not null default now(),
  disabled_at timestamptz,
  unique (live_session_id, kind, device_token)
);
alter table public.live_push_targets enable row level security;
revoke all on table public.live_push_targets from anon, authenticated;

create table public.live_push_outbox (
  id bigserial primary key,
  target_id uuid not null references public.live_push_targets(id) on delete cascade,
  push_type text not null check (push_type in ('alert', 'liveactivity')),
  payload jsonb not null,
  dedupe_key text not null unique,
  created_at timestamptz not null default now(),
  claimed_at timestamptz,
  sent_at timestamptz,
  error text
);
create index live_push_outbox_pending_idx on public.live_push_outbox (created_at) where claimed_at is null;
alter table public.live_push_outbox enable row level security;
revoke all on table public.live_push_outbox from anon, authenticated;
revoke all on sequence public.live_push_outbox_id_seq from anon, authenticated;

-- Register this device for the session behind a control token. Re-registering
-- the same token is a no-op; a new token for the same device kind is simply
-- another row (a Live Activity token changes when the activity restarts).
create or replace function public.live_control_register_push(
  p_token uuid, p_kind text, p_device_token text, p_environment text
)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_session uuid;
  v_user uuid;
begin
  select o_session_id, o_user_id into v_session, v_user from public.live_control_token_owner(p_token);
  insert into public.live_push_targets (live_session_id, user_id, kind, device_token, environment)
  values (v_session, v_user, p_kind, lower(p_device_token), p_environment)
  on conflict (live_session_id, kind, device_token) do update set disabled_at = null, environment = excluded.environment;
  return true;
end;
$$;
revoke all on function public.live_control_register_push(uuid, text, text, text) from public;
grant execute on function public.live_control_register_push(uuid, text, text, text) to anon, authenticated;

-- Seconds since 2001-01-01, how Swift's default Codable encodes a Date (the
-- Live Activity content-state is decoded with it).
create or replace function public.swift_date(p_at timestamptz)
returns double precision
language sql
immutable
as $$ select extract(epoch from p_at)::double precision - 978307200 $$;

-- What a native live screen shows for a session right now (LivePlan.swift).
create or replace function public.live_session_display(p_session_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_ls public.practice_live_sessions;
  v_acts uuid[];
  v_idx int;
  v_cur public.practice_activities;
  v_is_block boolean := false;
  v_is_scrim boolean := false;
  v_rotate boolean := true;
  v_names text[];
  v_n int := 0;
  v_trans_secs int := 120;
  v_station_secs int := 600;
  v_scrim_count int := 0;
  v_rot int;
  v_scrim int;
  v_phase_secs int := 0;
  v_end timestamptz;
  v_label text;
  v_title text;
  v_next text;
begin
  select * into v_ls from public.practice_live_sessions where id = p_session_id;
  if not found then return null; end if;

  select coalesce(array_agg(pa.id order by pa.position), '{}') into v_acts
  from public.practice_activities pa where pa.practice_id = v_ls.practice_id and pa.archived_at is null;
  v_idx := coalesce(array_position(v_acts, v_ls.current_practice_activity_id), 1);
  select * into v_cur from public.practice_activities where id = v_acts[v_idx];
  if not found then return null; end if;

  v_is_block := v_cur.type = 'station_block';
  v_is_scrim := v_cur.type = 'scrimmage';
  v_rot := coalesce(v_ls.current_rotation_number, 0);
  v_scrim := coalesce(v_ls.scrimmage_round_idx, 0);

  if v_is_block then
    select coalesce(sb.rotate, true),
           round(coalesce(nullif(sb.transition_duration_seconds, 0), 120) / 60.0)::int * 60,
           round(coalesce(nullif(sb.station_duration_seconds, 0), 600) / 60.0)::int * 60,
           coalesce((select array_agg(coalesce(s.name, '') order by s.position) from public.stations s
                     where s.station_block_id = sb.id and s.archived_at is null), '{}')
      into v_rotate, v_trans_secs, v_station_secs, v_names
    from public.station_blocks sb where sb.practice_activity_id = v_cur.id;
    v_n := coalesce(array_length(v_names, 1), 0);
  end if;
  if v_is_scrim then
    select coalesce(
      (select jsonb_array_length(ssb.rounds) from public.session_scrimmage_boards ssb
       where ssb.live_session_id = v_ls.id and ssb.practice_activity_id = v_cur.id
       order by ssb.created_at desc limit 1),
      case when jsonb_typeof(v_cur.scrimmage_rounds) = 'array' then jsonb_array_length(v_cur.scrimmage_rounds) end,
      (v_cur.scrimmage_config ->> 'rounds')::int, 0) into v_scrim_count;
  end if;

  v_phase_secs := case
    when v_is_scrim then case when v_ls.in_block_intro then 45 else coalesce(v_cur.duration_minutes, 0) * 60 end
    when v_is_block and v_ls.in_block_intro then case when v_trans_secs > 0 then v_trans_secs else 120 end
    when v_is_block and v_rotate and v_ls.in_transition then v_trans_secs
    when v_is_block then v_station_secs
    else coalesce(v_cur.duration_minutes, 0) * 60 end;

  v_label := case
    when v_is_block and v_ls.in_block_intro then 'Introduce stations'
    when v_is_block and v_ls.in_transition then 'Transition'
    when v_is_block and v_rotate then format('Rotation %s of %s', v_rot + 1, v_n)
    when v_is_block then 'Stations'
    when v_is_scrim and v_ls.in_block_intro then 'Scrimmage intro'
    when v_is_scrim and v_scrim_count > 0 then format('%s %s of %s', coalesce(v_cur.scrimmage_config ->> 'roundLabel', 'Round'), v_scrim + 1, v_scrim_count)
    when v_is_scrim then 'Scrimmage'
    else format('Activity %s of %s', v_idx, coalesce(array_length(v_acts, 1), 0)) end;

  v_title := case
    when v_is_block and v_ls.in_transition and v_rot + 1 < v_n then 'Rotate to ' || coalesce(nullif(v_names[v_rot + 2], ''), 'next station')
    when v_is_block and v_rotate and not v_ls.in_block_intro and v_rot < v_n then coalesce(nullif(v_names[v_rot + 1], ''), v_cur.name, 'Stations')
    else coalesce(v_cur.name, 'Untitled') end;

  select name into v_next from public.practice_activities where id = v_acts[v_idx + 1];
  v_end := v_ls.current_phase_started_at + make_interval(secs => v_ls.total_paused_seconds + v_phase_secs);

  return jsonb_build_object(
    'status', v_ls.status,
    'version', v_ls.version,
    'phase_key', concat_ws('|', v_ls.current_practice_activity_id, v_rot, v_ls.in_transition, v_ls.in_block_intro, v_scrim, v_ls.current_phase_started_at),
    'phase_seconds', v_phase_secs,
    'phase_end', v_end,
    'paused', v_ls.paused_at is not null,
    'paused_remaining', case when v_ls.paused_at is not null then floor(extract(epoch from (v_end - v_ls.paused_at)))::int end,
    'title', v_title,
    'phase_label', v_label,
    'next_up', v_next,
    'in_transition', v_ls.in_transition
  );
end;
$$;
revoke all on function public.live_session_display(uuid) from public, anon, authenticated;

-- Queue every alert that is due now. Two minutes left: from 2:00 until 1:00
-- left (so a -1m that jumps past 2:00 still gets it), only for phases over
-- 2:30. Time: up to 30 seconds after the end. Keyed by phase, cue and due
-- second, per device, so repeated sweeps never send twice.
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
  v_count int := 0;
  v_added int;
begin
  for r in
    select distinct ls.id from public.practice_live_sessions ls
    join public.live_push_targets t on t.live_session_id = ls.id and t.kind = 'alert' and t.disabled_at is null
    where ls.status = 'active' and ls.paused_at is null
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
      insert into public.live_push_outbox (target_id, push_type, payload, dedupe_key)
      select t.id, 'alert',
             jsonb_build_object('aps', jsonb_build_object(
               'alert', jsonb_build_object('title', case v_cue when 'warning' then 'Two minutes left' else 'Time' end, 'body', d ->> 'title'),
               'sound', case v_cue when 'warning' then 'beep.wav' else 'whistle.wav' end,
               'interruption-level', 'time-sensitive',
               'thread-id', r.id::text)),
             concat_ws('|', t.id, d ->> 'phase_key', v_cue, floor(extract(epoch from v_due))::bigint)
      from public.live_push_targets t
      where t.live_session_id = r.id and t.kind = 'alert' and t.disabled_at is null
      on conflict (dedupe_key) do nothing;
      get diagnostics v_added = row_count;
      v_count := v_count + v_added;
    end loop;
  end loop;
  return v_count;
end;
$$;
revoke all on function public.live_push_enqueue_due_alerts() from public, anon, authenticated;

-- Live Activity update for every change to a running session (or end, when
-- it finishes). content-state matches LivePracticeAttributes.ContentState.
create or replace function public.live_push_enqueue_activity_update()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  d jsonb;
  v_end timestamptz;
  v_ended boolean := new.status <> 'active';
begin
  if new.version = old.version and new.status = old.status then return new; end if;
  if not exists (select 1 from public.live_push_targets where live_session_id = new.id and kind = 'live_activity' and disabled_at is null) then
    return new;
  end if;
  d := public.live_session_display(new.id);
  if d is null then return new; end if;
  v_end := (d ->> 'phase_end')::timestamptz;
  insert into public.live_push_outbox (target_id, push_type, payload, dedupe_key)
  select t.id, 'liveactivity',
         jsonb_build_object('aps', jsonb_build_object(
           'timestamp', floor(extract(epoch from now()))::bigint,
           'event', case when v_ended then 'end' else 'update' end,
           'dismissal-date', case when v_ended then floor(extract(epoch from now()))::bigint end,
           'content-state', jsonb_build_object(
             'title', d ->> 'title',
             'phaseLabel', d ->> 'phase_label',
             'phaseEnd', public.swift_date(v_end),
             'phaseStart', public.swift_date(v_end - make_interval(secs => (d ->> 'phase_seconds')::int)),
             'pausedRemaining', (d ->> 'paused_remaining')::int,
             'nextUp', d ->> 'next_up',
             'inTransition', (d ->> 'in_transition')::boolean))),
         concat_ws('|', t.id, 'la', new.version, new.status)
  from public.live_push_targets t
  where t.live_session_id = new.id and t.kind = 'live_activity' and t.disabled_at is null
  on conflict (dedupe_key) do nothing;
  perform public.live_push_kick();
  return new;
end;
$$;

create trigger practice_live_sessions_push_activity
  after update on public.practice_live_sessions
  for each row execute function public.live_push_enqueue_activity_update();

-- Ask the send-live-push Edge Function to drain the outbox (same Vault
-- entries and shared secret as the notify-* functions). Fire and forget: if
-- it's missed, the next sweep kicks again while anything is pending.
create or replace function public.live_push_kick()
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_secret text;
  v_base text;
begin
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'team_staff_notify_webhook_secret';
  select decrypted_secret into v_base from vault.decrypted_secrets where name = 'functions_base_url';
  if v_base is null then return; end if;
  perform net.http_post(
    url := v_base || '/send-live-push',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-webhook-secret', v_secret),
    body := '{}'::jsonb);
exception when others then
  raise warning 'live_push_kick failed: %', sqlerrm;
end;
$$;
revoke all on function public.live_push_kick() from public, anon, authenticated;

-- The Edge Function's view of the queue: claim up to p_limit unclaimed rows
-- (skip locked, so two drains never send the same push), dropping anything
-- older than 45 seconds as too late to be useful.
create or replace function public.live_push_claim(p_limit int default 100)
returns table (id bigint, push_type text, payload jsonb, device_token text, environment text, target_id uuid)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  update public.live_push_outbox o set claimed_at = now(), error = 'expired'
  where o.claimed_at is null and o.created_at < now() - interval '45 seconds';
  return query
  with c as (
    select o.id from public.live_push_outbox o
    where o.claimed_at is null
    order by o.id
    limit p_limit
    for update skip locked
  )
  update public.live_push_outbox o set claimed_at = now()
  from c, public.live_push_targets t
  where o.id = c.id and t.id = o.target_id
  returning o.id, o.push_type, o.payload, t.device_token, t.environment, t.id;
end;
$$;

-- Record the outcome per row; an APNs "this token is dead" disables the target.
create or replace function public.live_push_report(p_id bigint, p_ok boolean, p_error text default null, p_disable_target boolean default false)
returns void
language sql
security definer
set search_path to 'public'
as $$
  update public.live_push_outbox set sent_at = case when p_ok then now() end, error = p_error where id = p_id;
  update public.live_push_targets set disabled_at = now()
  where p_disable_target and id = (select target_id from public.live_push_outbox where id = p_id);
$$;
revoke all on function public.live_push_claim(int) from public, anon, authenticated;
revoke all on function public.live_push_report(bigint, boolean, text, boolean) from public, anon, authenticated;
grant execute on function public.live_push_claim(int) to service_role;
grant execute on function public.live_push_report(bigint, boolean, text, boolean) to service_role;

-- The sweep: alerts first (so a transition's "Time" is computed before the
-- same sweep advances past it), then timed advances, then one kick if
-- anything is waiting.
create or replace function public.live_session_sweep()
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  perform public.live_push_enqueue_due_alerts();
  perform public.live_session_run_timed_advances();
  if exists (select 1 from public.live_push_outbox where claimed_at is null) then
    perform public.live_push_kick();
  end if;
end;
$$;
revoke all on function public.live_session_sweep() from public, anon, authenticated;

select cron.schedule('live-session-timed-advances', '5 seconds', $cron$select public.live_session_sweep()$cron$);
select cron.schedule('purge-live-push-outbox', '23 4 * * *', $cron$delete from public.live_push_outbox where created_at < now() - interval '1 day'$cron$);
