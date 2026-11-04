-- iOS app, phase 0: deliver the two-minute and Time cues through the Live
-- Activity itself (an ActivityKit update carrying an alert: it lights the
-- lock-screen activity, plays the sound and, mirrored to the Apple Watch,
-- taps the wrist) instead of a separate notification banner, and switch the
-- lock-screen clock to a red overtime count-up at Time. Before this the
-- activity's clock stopped at 0:00 while the live screen went negative.
--
-- Per coach on a session: if they have a live Live Activity target, the cue
-- goes to it as an alerting update; otherwise to their alert target as
-- before (Live Activities switched off, or an older build).

-- The lock-screen state for a session right now (LivePracticeAttributes
-- .ContentState; dates in seconds since 2001, as Swift decodes a Date).
create or replace function public.live_activity_content_state(p_display jsonb)
returns jsonb
language sql
stable
as $$
  select jsonb_build_object(
    'title', p_display ->> 'title',
    'phaseLabel', p_display ->> 'phase_label',
    'phaseEnd', public.swift_date((p_display ->> 'phase_end')::timestamptz),
    'phaseStart', public.swift_date((p_display ->> 'phase_end')::timestamptz - make_interval(secs => (p_display ->> 'phase_seconds')::int)),
    'pausedRemaining', (p_display ->> 'paused_remaining')::int,
    'nextUp', p_display ->> 'next_up',
    'inTransition', (p_display ->> 'in_transition')::boolean,
    'overtime', not (p_display ->> 'paused')::boolean and now() >= (p_display ->> 'phase_end')::timestamptz)
$$;
revoke all on function public.live_activity_content_state(jsonb) from public, anon, authenticated;

create or replace function public.live_push_enqueue_activity_update()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  d jsonb;
  v_ended boolean := new.status <> 'active';
begin
  if new.version = old.version and new.status = old.status then return new; end if;
  if not exists (select 1 from public.live_push_targets where live_session_id = new.id and kind = 'live_activity' and disabled_at is null) then
    return new;
  end if;
  d := public.live_session_display(new.id);
  if d is null then return new; end if;
  insert into public.live_push_outbox (target_id, push_type, payload, dedupe_key)
  select t.id, 'liveactivity',
         jsonb_build_object('aps', jsonb_build_object(
           'timestamp', floor(extract(epoch from now()))::bigint,
           'event', case when v_ended then 'end' else 'update' end,
           'dismissal-date', case when v_ended then floor(extract(epoch from now()))::bigint end,
           'content-state', public.live_activity_content_state(d))),
         concat_ws('|', t.id, 'la', new.version, new.status)
  from public.live_push_targets t
  where t.live_session_id = new.id and t.kind = 'live_activity' and t.disabled_at is null
  on conflict (dedupe_key) do nothing;
  perform public.live_push_kick();
  return new;
end;
$$;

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
