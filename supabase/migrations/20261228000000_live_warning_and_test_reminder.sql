-- Reminders (iOS app), from the first test on a real phone:
--
-- 1. The warning before time's up is each coach's own: on or off, and 1 to 5
--    minutes before (was two minutes for everyone). It joins the coach's
--    reminder settings as 'live_warning', and the pushes to a locked phone
--    follow it.
-- 2. send_my_test_reminder: a reminder to your own devices, to see that they
--    arrive.
--
-- The app already on phones keeps working: it never shows a kind it doesn't
-- know, and an unchanged setting is still two minutes.

alter table public.coach_reminder_settings drop constraint coach_reminder_settings_kind_check;
alter table public.coach_reminder_settings add constraint coach_reminder_settings_kind_check
  check (kind in ('starts_soon', 'no_plan', 'attendance', 'running_long', 'station_task', 'practice_planned', 'live_warning'));
alter table public.coach_reminder_settings add constraint coach_reminder_settings_live_warning_check
  check (kind <> 'live_warning' or lead_minutes between 1 and 5);

create or replace function public.reminder_defaults()
returns table (kind text, enabled boolean, lead_minutes int)
language sql
immutable
as $$
  values ('starts_soon', true, 30), ('no_plan', true, 1440), ('attendance', true, 10),
         ('running_long', true, 10), ('station_task', true, 1440), ('practice_planned', true, null::int),
         ('live_warning', true, 2)
$$;

-- As in 20261226000200, except that the warning goes out once per lead time
-- in use, to the coaches who chose it.
create or replace function public.live_push_enqueue_due_alerts()
returns int
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  c record;
  d jsonb;
  v_end timestamptz;
  v_secs int;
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
    for c in
      select 'time'::text as cue, 0 as lead
      union
      select 'warning', s.lead_minutes
      from public.live_push_targets t
      cross join lateral public.reminder_setting(t.user_id, 'live_warning') s
      where t.live_session_id = r.id and t.disabled_at is null and s.enabled
    loop
      v_due := v_end - make_interval(mins => c.lead);
      continue when c.cue = 'warning' and not (v_secs > c.lead * 60 + 30 and now() >= v_due - interval '7 seconds'
                                               and now() < v_due + make_interval(secs => least(60, c.lead * 30)));
      continue when c.cue = 'time' and not (now() >= v_due - interval '7 seconds' and now() < v_due + interval '30 seconds');
      v_title := case when c.cue = 'time' then 'Time'
                      when c.lead = 1 then 'One minute left'
                      else (array['One', 'Two', 'Three', 'Four', 'Five'])[c.lead] || ' minutes left' end;
      v_sound := case c.cue when 'warning' then 'beep.wav' else 'whistle.wav' end;

      -- Coaches with a Live Activity: an alerting update (Time also flips
      -- the clock to overtime, via live_activity_content_state).
      insert into public.live_push_outbox (target_id, push_type, payload, dedupe_key, not_before, cue, cue_due, phase_key)
      select t.id, 'liveactivity',
             jsonb_build_object('aps', jsonb_build_object(
               'timestamp', floor(extract(epoch from greatest(now(), v_due)))::bigint,
               'event', 'update',
               'content-state', public.live_activity_content_state(d) || jsonb_build_object('overtime', c.cue = 'time'),
               'alert', jsonb_build_object('title', v_title, 'body', d ->> 'title', 'sound', v_sound))),
             concat_ws('|', t.id, d ->> 'phase_key', c.cue, floor(extract(epoch from v_due))::bigint),
             v_due - interval '0.5 seconds', c.cue, v_due, d ->> 'phase_key'
      from public.live_push_targets t
      where t.live_session_id = r.id and t.kind = 'live_activity' and t.disabled_at is null
        and (c.cue = 'time' or exists (
          select 1 from public.reminder_setting(t.user_id, 'live_warning') s where s.enabled and s.lead_minutes = c.lead))
      on conflict (dedupe_key) do nothing;
      get diagnostics v_added = row_count;
      v_count := v_count + v_added;

      -- Everyone else: the notification.
      insert into public.live_push_outbox (target_id, push_type, payload, dedupe_key, not_before, cue, cue_due, phase_key)
      select t.id, 'alert',
             jsonb_build_object('aps', jsonb_build_object(
               'alert', jsonb_build_object('title', v_title, 'body', d ->> 'title'),
               'sound', v_sound,
               'interruption-level', 'time-sensitive',
               'thread-id', r.id::text)),
             concat_ws('|', t.id, d ->> 'phase_key', c.cue, floor(extract(epoch from v_due))::bigint),
             v_due - interval '0.5 seconds', c.cue, v_due, d ->> 'phase_key'
      from public.live_push_targets t
      where t.live_session_id = r.id and t.kind = 'alert' and t.disabled_at is null
        and (c.cue = 'time' or exists (
          select 1 from public.reminder_setting(t.user_id, 'live_warning') s where s.enabled and s.lead_minutes = c.lead))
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
revoke all on function public.live_push_enqueue_due_alerts() from public, anon, authenticated;

-- As in 20261226000200, with the coach's own warning time.
create or replace function public.live_push_claim(p_limit int default 100)
returns table (id bigint, push_type text, payload jsonb, device_token text, environment text, target_id uuid)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  update public.live_push_outbox o set claimed_at = now(), error = 'expired'
  where o.claimed_at is null and o.created_at < now() - interval '45 seconds';
  -- A cue that no longer fits the clock (paused, time added, moved on, ended)
  -- or the coach's settings.
  update public.live_push_outbox o set claimed_at = now(), error = 'stale'
  where o.claimed_at is null and o.cue is not null and o.not_before <= now()
    and not exists (
      select 1 from public.live_push_targets t
      join public.practice_live_sessions ls on ls.id = t.live_session_id
      cross join lateral (select public.live_session_display(ls.id) as v) d
      cross join lateral public.reminder_setting(t.user_id, 'live_warning') w
      where t.id = o.target_id and ls.status = 'active' and ls.paused_at is null
        and d.v ->> 'phase_key' = o.phase_key
        and (o.cue = 'time' or w.enabled)
        and (d.v ->> 'phase_end')::timestamptz
            - case o.cue when 'warning' then make_interval(mins => w.lead_minutes) else interval '0' end = o.cue_due);
  update public.reminder_push_outbox o set claimed_at = now(), error = 'expired'
  where o.claimed_at is null and o.created_at < now() - interval '10 minutes';
  return query
  with c as (
    select o.id from public.live_push_outbox o
    where o.claimed_at is null and (o.not_before is null or o.not_before <= now())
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
revoke all on function public.live_push_claim(int) from public, anon, authenticated;
grant execute on function public.live_push_claim(int) to service_role;

-- A test reminder to the caller's own devices: how many it went to. Once
-- every 10 seconds at most.
create or replace function public.send_my_test_reminder()
returns int
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  perform public.reminder_enqueue(auth.uid(), 'test', 'test:' || floor(extract(epoch from now()) / 10)::bigint, null,
                                  'Reminders are working', 'This is how a practice reminder will look.', null);
  -- Now, not at the next one-minute sweep.
  perform public.live_push_kick();
  return (select count(*)::int from public.device_push_tokens where user_id = auth.uid() and disabled_at is null);
end;
$$;
revoke all on function public.send_my_test_reminder() from public, anon;
grant execute on function public.send_my_test_reminder() to authenticated;
