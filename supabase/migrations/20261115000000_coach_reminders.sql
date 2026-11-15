-- iOS app, phase 3: coach reminders sent as pushes, each with a per-coach
-- on/off switch and lead time.
--
--   starts_soon       practice starts in N minutes (tap opens Practice Setup)
--   no_plan           practice in N minutes and still no plan (planners only)
--   attendance        practice started N minutes ago, attendance not taken
--   running_long      a live practice is N minutes past its scheduled end
--                     (the coach running it)
--   station_task      you were asked to plan a station (on assignment), and
--                     again N minutes before practice if it's still unplanned
--   practice_planned  a practice you coach was just planned by another coach
--
-- Devices register their APNs token for the signed-in coach
-- (register_device_push). A one-minute pg_cron sweep queues whatever is due
-- into reminder_push_outbox, one row per device, keyed so each reminder goes
-- out once (a rescheduled practice gets a new key). The existing
-- send-live-push Edge Function drains it: live_push_claim also hands out
-- reminder rows, with negative ids so live_push_report can tell them apart.
-- No Edge Function change or redeploy is needed.

-- ── Devices ────────────────────────────────────────────────────────────────
create table public.device_push_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  device_token text not null unique check (device_token ~ '^[0-9a-f]+$' and length(device_token) between 32 and 400),
  environment text not null check (environment in ('sandbox', 'production')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  disabled_at timestamptz
);
alter table public.device_push_tokens enable row level security;
revoke all on table public.device_push_tokens from anon, authenticated;

-- A device belongs to whoever signed in on it last.
create or replace function public.register_device_push(p_device_token text, p_environment text)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  insert into public.device_push_tokens (user_id, device_token, environment)
  values (auth.uid(), lower(p_device_token), p_environment)
  on conflict (device_token) do update
    set user_id = auth.uid(), environment = excluded.environment, updated_at = now(), disabled_at = null;
  return true;
end;
$$;

-- Signing out stops this device getting the coach's reminders.
create or replace function public.unregister_device_push(p_device_token text)
returns boolean
language sql
security definer
set search_path to 'public'
as $$
  with d as (delete from public.device_push_tokens where device_token = lower(p_device_token) and user_id = auth.uid() returning 1)
  select exists (select 1 from d);
$$;
revoke all on function public.register_device_push(text, text) from public, anon;
revoke all on function public.unregister_device_push(text) from public, anon;
grant execute on function public.register_device_push(text, text) to authenticated;
grant execute on function public.unregister_device_push(text) to authenticated;

-- ── Settings ───────────────────────────────────────────────────────────────
create table public.coach_reminder_settings (
  user_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('starts_soon', 'no_plan', 'attendance', 'running_long', 'station_task', 'practice_planned')),
  enabled boolean not null,
  lead_minutes int check (lead_minutes between 0 and 10080),
  updated_at timestamptz not null default now(),
  primary key (user_id, kind)
);
alter table public.coach_reminder_settings enable row level security;
revoke all on table public.coach_reminder_settings from anon, authenticated;

-- Defaults for a coach who never changed a setting. lead_minutes means:
-- starts_soon / no_plan / station_task: minutes before the start;
-- attendance: minutes after the start; running_long: minutes past the end.
create or replace function public.reminder_defaults()
returns table (kind text, enabled boolean, lead_minutes int)
language sql
immutable
as $$
  values ('starts_soon', true, 30), ('no_plan', true, 1440), ('attendance', true, 10),
         ('running_long', true, 10), ('station_task', true, 1440), ('practice_planned', true, null::int)
$$;

create or replace function public.reminder_setting(p_user uuid, p_kind text)
returns table (enabled boolean, lead_minutes int)
language sql
stable
security definer
set search_path to 'public'
as $$
  select coalesce(s.enabled, d.enabled), coalesce(s.lead_minutes, d.lead_minutes)
  from public.reminder_defaults() d
  left join public.coach_reminder_settings s on s.user_id = p_user and s.kind = d.kind
  where d.kind = p_kind
$$;
revoke all on function public.reminder_setting(uuid, text) from public, anon, authenticated;

create or replace function public.get_my_reminder_settings()
returns jsonb
language sql
stable
security definer
set search_path to 'public'
as $$
  select coalesce(jsonb_agg(jsonb_build_object('kind', d.kind,
           'enabled', coalesce(s.enabled, d.enabled),
           'lead_minutes', coalesce(s.lead_minutes, d.lead_minutes)) order by d.kind), '[]'::jsonb)
  from public.reminder_defaults() d
  left join public.coach_reminder_settings s on s.user_id = auth.uid() and s.kind = d.kind
  where auth.uid() is not null
$$;

create or replace function public.set_my_reminder_setting(p_kind text, p_enabled boolean, p_lead_minutes int default null)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  insert into public.coach_reminder_settings (user_id, kind, enabled, lead_minutes)
  values (auth.uid(), p_kind, p_enabled,
          coalesce(p_lead_minutes, (select d.lead_minutes from public.reminder_defaults() d where d.kind = p_kind)))
  on conflict (user_id, kind) do update
    set enabled = excluded.enabled, lead_minutes = excluded.lead_minutes, updated_at = now();
  return true;
end;
$$;
revoke all on function public.get_my_reminder_settings() from public, anon;
revoke all on function public.set_my_reminder_setting(text, boolean, int) from public, anon;
grant execute on function public.get_my_reminder_settings() to authenticated;
grant execute on function public.set_my_reminder_setting(text, boolean, int) to authenticated;

-- ── Outbox ─────────────────────────────────────────────────────────────────
create table public.reminder_push_outbox (
  id bigserial primary key,
  device_id uuid not null references public.device_push_tokens(id) on delete cascade,
  user_id uuid not null,
  kind text not null,
  practice_id uuid,
  payload jsonb not null,
  dedupe_key text not null unique,
  created_at timestamptz not null default now(),
  claimed_at timestamptz,
  sent_at timestamptz,
  error text
);
create index reminder_push_outbox_pending_idx on public.reminder_push_outbox (created_at) where claimed_at is null;
alter table public.reminder_push_outbox enable row level security;
revoke all on table public.reminder_push_outbox from anon, authenticated;
revoke all on sequence public.reminder_push_outbox_id_seq from anon, authenticated;

-- Queue one reminder for every active device of a coach who has it switched
-- on. Returns how many rows were queued (0 when already sent).
create or replace function public.reminder_enqueue(
  p_user uuid, p_kind text, p_key text, p_practice uuid, p_title text, p_body text, p_route text
)
returns int
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_n int;
begin
  insert into public.reminder_push_outbox (device_id, user_id, kind, practice_id, payload, dedupe_key)
  select d.id, p_user, p_kind, p_practice,
         jsonb_build_object(
           'aps', jsonb_build_object('alert', jsonb_build_object('title', p_title, 'body', p_body), 'sound', 'default',
                                     'thread-id', coalesce(p_practice::text, p_kind)),
           'rop', jsonb_build_object('kind', p_kind, 'route', p_route, 'practiceId', p_practice)),
         p_key || ':' || d.id
  from public.device_push_tokens d
  where d.user_id = p_user and d.disabled_at is null
  on conflict (dedupe_key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;
revoke all on function public.reminder_enqueue(uuid, text, text, uuid, text, text, text) from public, anon, authenticated;

-- Who coaches a team: its owner plus head and assistant coaches with an account.
create or replace function public.team_coach_users(p_team uuid, p_planners_only boolean default false)
returns setof uuid
language sql
stable
security definer
set search_path to 'public'
as $$
  select t.owner_user_id from public.teams t where t.id = p_team and t.owner_user_id is not null
  union
  select s.user_id from public.team_staff s
  where s.team_id = p_team and s.archived_at is null and s.user_id is not null
    and (s.role = 'head_coach' or (s.role = 'assistant_coach' and (not p_planners_only or coalesce(s.can_build_practices, false))))
$$;
revoke all on function public.team_coach_users(uuid, boolean) from public, anon, authenticated;

-- "Tue 8:07 AM", "Today 10:00 AM" in the team's time zone.
create or replace function public.reminder_when(p_at timestamptz, p_tz text)
returns text
language sql
stable
as $$
  select case when (p_at at time zone coalesce(p_tz, 'UTC'))::date = (now() at time zone coalesce(p_tz, 'UTC'))::date then 'Today'
              when (p_at at time zone coalesce(p_tz, 'UTC'))::date = (now() at time zone coalesce(p_tz, 'UTC'))::date + 1 then 'Tomorrow'
              else to_char(p_at at time zone coalesce(p_tz, 'UTC'), 'Dy') end
         || ' ' || to_char(p_at at time zone coalesce(p_tz, 'UTC'), 'FMHH12:MI AM')
$$;

create or replace function public.reminder_time(p_at timestamptz, p_tz text)
returns text
language sql
stable
as $$ select to_char(p_at at time zone coalesce(p_tz, 'UTC'), 'FMHH12:MI AM') $$;

-- Port of stationIsPlanned (src/constants.js).
create or replace function public.station_is_planned(p_station uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select s.library_activity_id is not null or s.station_updated_at is not null
      or coalesce(trim(s.description), '') <> '' or coalesce(trim(s.coaching_points), '') <> ''
      or exists (select 1 from public.station_equipment e where e.station_id = s.id)
      or (coalesce(trim(s.name), '') <> '' and trim(s.name) !~ '^Station \d+$')
  from public.stations s where s.id = p_station
$$;
revoke all on function public.station_is_planned(uuid) from public, anon, authenticated;

-- Everything due right now. Upcoming practices only: scheduled, not
-- archived, team not archived, and in the next 8 days (the longest lead).
create or replace function public.reminders_enqueue_due()
returns int
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  v_total int := 0;
  v_mins int;
  v_name text;
begin
  -- Practice starts soon / no plan yet.
  for r in
    select p.id, p.scheduled_at, p.team_id, t.name as team_name, t.timezone, p.location_name_snapshot,
           exists (select 1 from public.practice_activities a where a.practice_id = p.id and a.archived_at is null) as planned,
           exists (select 1 from public.practice_live_sessions ls where ls.practice_id = p.id and ls.status = 'active') as live
    from public.practices p join public.teams t on t.id = p.team_id
    where p.status = 'scheduled' and p.archived_at is null and t.archived_at is null
      and p.scheduled_at > now() and p.scheduled_at < now() + interval '8 days'
  loop
    for v_name in select 'starts_soon' union all select 'no_plan' loop
      if v_name = 'starts_soon' and r.live then continue; end if;
      if v_name = 'no_plan' and r.planned then continue; end if;
      declare u uuid; s record;
      begin
        for u in select public.team_coach_users(r.team_id, v_name = 'no_plan') loop
          select * into s from public.reminder_setting(u, v_name);
          if not s.enabled or now() < r.scheduled_at - make_interval(mins => s.lead_minutes) then continue; end if;
          v_mins := ceil(extract(epoch from r.scheduled_at - now()) / 60);
          if v_name = 'starts_soon' then
            v_total := v_total + public.reminder_enqueue(u, 'starts_soon',
              'starts_soon:' || r.id || ':' || extract(epoch from r.scheduled_at)::bigint, r.id,
              r.team_name || ' practice ' || case when v_mins >= 1440 then public.reminder_when(r.scheduled_at, r.timezone)
                when v_mins >= 120 then 'in ' || (v_mins / 60) || ' hours' when v_mins >= 60 then 'in 1 hour' else 'in ' || v_mins || ' min' end,
              'Starts ' || public.reminder_time(r.scheduled_at, r.timezone)
                || coalesce(' at ' || nullif(r.location_name_snapshot, ''), '') || '. Tap to set up attendance.',
              'setup');
          else
            v_total := v_total + public.reminder_enqueue(u, 'no_plan',
              'no_plan:' || r.id || ':' || extract(epoch from r.scheduled_at)::bigint, r.id,
              'No plan yet for ' || r.team_name,
              'Practice ' || public.reminder_when(r.scheduled_at, r.timezone) || ' has no plan. Tap to plan it.',
              'plan');
          end if;
        end loop;
      end;
    end loop;
  end loop;

  -- Attendance not taken: started, still within its scheduled time (2 hours
  -- if no length), no live session set up and no attendance recorded.
  for r in
    select p.id, p.scheduled_at, p.team_id, t.name as team_name, t.timezone
    from public.practices p join public.teams t on t.id = p.team_id
    where p.status = 'scheduled' and p.archived_at is null and t.archived_at is null
      and p.scheduled_at <= now()
      and now() < p.scheduled_at + make_interval(mins => coalesce(nullif(p.scheduled_duration_minutes, 0), 120))
      and not exists (select 1 from public.practice_live_sessions ls where ls.practice_id = p.id and ls.setup_confirmed_at is not null)
      and not exists (select 1 from public.session_attendance sa join public.practice_live_sessions ls on ls.id = sa.session_id where ls.practice_id = p.id)
  loop
    declare u uuid; s record;
    begin
      for u in select public.team_coach_users(r.team_id) loop
        select * into s from public.reminder_setting(u, 'attendance');
        if not s.enabled or now() < r.scheduled_at + make_interval(mins => s.lead_minutes) then continue; end if;
        v_total := v_total + public.reminder_enqueue(u, 'attendance',
          'attendance:' || r.id || ':' || extract(epoch from r.scheduled_at)::bigint, r.id,
          'Attendance not taken',
          r.team_name || ' practice started at ' || public.reminder_time(r.scheduled_at, r.timezone) || '. Tap to take attendance.',
          'setup');
      end loop;
    end;
  end loop;

  -- Running long: the coach running a live practice, past its scheduled end.
  for r in
    select ls.id as session_id, ls.controller_user_id, p.id, p.team_id, t.name as team_name, t.timezone,
           p.scheduled_at + make_interval(mins => p.scheduled_duration_minutes) as ends_at
    from public.practice_live_sessions ls
    join public.practices p on p.id = ls.practice_id
    join public.teams t on t.id = p.team_id
    where ls.status = 'active' and ls.setup_confirmed_at is not null and ls.controller_user_id is not null
      and p.scheduled_at is not null and coalesce(p.scheduled_duration_minutes, 0) > 0
      and ls.created_at > now() - interval '6 hours'
  loop
    declare s record;
    begin
      select * into s from public.reminder_setting(r.controller_user_id, 'running_long');
      if s.enabled and now() >= r.ends_at + make_interval(mins => s.lead_minutes) then
        v_total := v_total + public.reminder_enqueue(r.controller_user_id, 'running_long',
          'running_long:' || r.session_id, r.id,
          'Practice is running long',
          r.team_name || ' was scheduled to end at ' || public.reminder_time(r.ends_at, r.timezone) || '.',
          'live');
      end if;
    end;
  end loop;

  -- Station planning: on assignment (a fresh notice nobody's acted on).
  for r in
    select n.id, n.assigned_user_id, n.practice_id, n.station_name, n.practice_name, t.name as team_name, t.timezone, p.scheduled_at
    from public.station_assignment_notices n
    join public.practices p on p.id = n.practice_id
    join public.teams t on t.id = n.team_id
    where n.acknowledged_at is null and n.created_at > now() - interval '15 minutes'
      and n.assigned_user_id is not null and n.assigned_user_id is distinct from n.assigned_by
      and p.archived_at is null and coalesce(p.status, '') not in ('cancelled', 'completed')
  loop
    declare s record;
    begin
      select * into s from public.reminder_setting(r.assigned_user_id, 'station_task');
      if s.enabled then
        v_total := v_total + public.reminder_enqueue(r.assigned_user_id, 'station_task',
          'station_assigned:' || r.id, r.practice_id,
          'Plan your station',
          'You''ve been asked to plan ' || coalesce(nullif(r.station_name, ''), 'a station') || ' for ' || r.team_name
            || coalesce(' (' || public.reminder_when(r.scheduled_at, r.timezone) || ')', '') || '.',
          'plan');
      end if;
    end;
  end loop;

  -- Station planning: still unplanned as practice gets close.
  for r in
    select st.id as station_id, st.name as station_name, ts.user_id, p.id, p.scheduled_at, t.name as team_name, t.timezone
    from public.stations st
    join public.team_staff ts on ts.id = st.delegated_to and ts.archived_at is null and ts.user_id is not null
    join public.station_blocks b on b.id = st.station_block_id
    join public.practice_activities a on a.id = b.practice_activity_id and a.archived_at is null
    join public.practices p on p.id = a.practice_id
    join public.teams t on t.id = p.team_id
    where st.archived_at is null and p.status = 'scheduled' and p.archived_at is null and t.archived_at is null
      and p.scheduled_at > now() and p.scheduled_at < now() + interval '8 days'
  loop
    declare s record;
    begin
      select * into s from public.reminder_setting(r.user_id, 'station_task');
      -- Just asked (the assignment push went out): no second push on top of it.
      if s.enabled and now() >= r.scheduled_at - make_interval(mins => s.lead_minutes)
         and not public.station_is_planned(r.station_id)
         and not exists (select 1 from public.station_assignment_notices n
                         where n.station_id = r.station_id and n.created_at > now() - interval '6 hours') then
        v_total := v_total + public.reminder_enqueue(r.user_id, 'station_task',
          'station_due:' || r.station_id || ':' || extract(epoch from r.scheduled_at)::bigint, r.id,
          'Your station still needs a plan',
          coalesce(nullif(r.station_name, ''), 'Your station') || ' for ' || r.team_name || ' practice '
            || public.reminder_when(r.scheduled_at, r.timezone) || '. Tap to plan it.',
          'plan');
      end if;
    end;
  end loop;

  -- Practice planned: the plan's first activity was saved 1-15 minutes ago
  -- (a minute's grace so the whole save has landed), by someone else.
  for r in
    select p.id, p.scheduled_at, p.team_id, p.last_edited_by, t.name as team_name, t.timezone,
           x.n, x.mins, coalesce(nullif(trim(coalesce(pr.first_name, '') || ' ' || coalesce(pr.last_name, '')), ''), 'A coach') as who
    from public.practices p
    join public.teams t on t.id = p.team_id
    join lateral (select count(*) as n, coalesce(sum(a.duration_minutes), 0) as mins, min(a.created_at) as first_at
                  from public.practice_activities a where a.practice_id = p.id and a.archived_at is null) x on true
    left join public.profiles pr on pr.id = p.last_edited_by
    where p.status = 'scheduled' and p.archived_at is null and t.archived_at is null
      and p.scheduled_at > now() and x.n > 0
      and x.first_at between now() - interval '15 minutes' and now() - interval '1 minute'
  loop
    declare u uuid; s record;
    begin
      for u in select public.team_coach_users(r.team_id) loop
        if u = r.last_edited_by then continue; end if;
        select * into s from public.reminder_setting(u, 'practice_planned');
        if not s.enabled then continue; end if;
        v_total := v_total + public.reminder_enqueue(u, 'practice_planned',
          'planned:' || r.id, r.id,
          'Practice planned',
          r.who || ' planned ' || r.team_name || ' practice ' || public.reminder_when(r.scheduled_at, r.timezone)
            || ' (' || r.n || ' activit' || case when r.n = 1 then 'y' else 'ies' end || ').',
          'practice');
      end loop;
    end;
  end loop;

  return v_total;
end;
$$;
revoke all on function public.reminders_enqueue_due() from public, anon, authenticated;

create or replace function public.reminders_sweep()
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  perform public.reminders_enqueue_due();
  if exists (select 1 from public.reminder_push_outbox where claimed_at is null) then
    perform public.live_push_kick();
  end if;
end;
$$;
revoke all on function public.reminders_sweep() from public, anon, authenticated;

-- ── Sending: the live push sender drains both queues ───────────────────────
-- Reminder rows come out with negative ids; reminders older than 10 minutes
-- are dropped as stale.
create or replace function public.live_push_claim(p_limit int default 100)
returns table (id bigint, push_type text, payload jsonb, device_token text, environment text, target_id uuid)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  update public.live_push_outbox o set claimed_at = now(), error = 'expired'
  where o.claimed_at is null and o.created_at < now() - interval '45 seconds';
  update public.reminder_push_outbox o set claimed_at = now(), error = 'expired'
  where o.claimed_at is null and o.created_at < now() - interval '10 minutes';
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
  return query
  with c as (
    select o.id from public.reminder_push_outbox o
    where o.claimed_at is null
    order by o.id
    limit p_limit
    for update skip locked
  )
  update public.reminder_push_outbox o set claimed_at = now()
  from c, public.device_push_tokens d
  where o.id = c.id and d.id = o.device_id
  returning -o.id, 'alert'::text, o.payload, d.device_token, d.environment, d.id;
end;
$$;

create or replace function public.live_push_report(p_id bigint, p_ok boolean, p_error text default null, p_disable_target boolean default false)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if p_id < 0 then
    update public.reminder_push_outbox set sent_at = case when p_ok then now() end, error = p_error where id = -p_id;
    update public.device_push_tokens set disabled_at = now()
    where p_disable_target and id = (select device_id from public.reminder_push_outbox where id = -p_id);
  else
    update public.live_push_outbox set sent_at = case when p_ok then now() end, error = p_error where id = p_id;
    update public.live_push_targets set disabled_at = now()
    where p_disable_target and id = (select target_id from public.live_push_outbox where id = p_id);
  end if;
end;
$$;
revoke all on function public.live_push_claim(int) from public, anon, authenticated;
revoke all on function public.live_push_report(bigint, boolean, text, boolean) from public, anon, authenticated;
grant execute on function public.live_push_claim(int) to service_role;
grant execute on function public.live_push_report(bigint, boolean, text, boolean) to service_role;

select cron.schedule('coach-reminders', '* * * * *', $cron$select public.reminders_sweep()$cron$);
select cron.schedule('purge-reminder-push-outbox', '29 4 * * *', $cron$delete from public.reminder_push_outbox where created_at < now() - interval '30 days'$cron$);
