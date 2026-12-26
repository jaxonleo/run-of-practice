-- Live practice cues on time (iOS app). The sweep runs every 5 seconds and
-- used to queue a cue only once it was due, so "Time" reached a locked phone
-- 1 to 6 seconds late before Apple's own delivery time. Cues are now queued
-- up to 7 seconds early with a send time (not_before), send-live-push waits
-- for it, and the claim drops a cue whose clock has changed since (paused,
-- time added, moved on, ended); the new time gets its own cue.
--
-- Safe with the older send-live-push: it leaves an early row for the next
-- sweep's kick, which is no later than before.

alter table public.live_push_outbox
  add column not_before timestamptz,
  add column cue text check (cue in ('warning', 'time')),
  add column cue_due timestamptz,
  add column phase_key text;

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
      continue when v_cue = 'warning' and not (v_secs > 150 and now() >= v_due - interval '7 seconds' and now() < v_end - interval '60 seconds');
      continue when v_cue = 'time' and not (now() >= v_due - interval '7 seconds' and now() < v_due + interval '30 seconds');
      v_title := case v_cue when 'warning' then 'Two minutes left' else 'Time' end;
      v_sound := case v_cue when 'warning' then 'beep.wav' else 'whistle.wav' end;

      -- Coaches with a Live Activity: an alerting update (Time also flips
      -- the clock to overtime, via live_activity_content_state).
      insert into public.live_push_outbox (target_id, push_type, payload, dedupe_key, not_before, cue, cue_due, phase_key)
      select t.id, 'liveactivity',
             jsonb_build_object('aps', jsonb_build_object(
               'timestamp', floor(extract(epoch from greatest(now(), v_due)))::bigint,
               'event', 'update',
               'content-state', public.live_activity_content_state(d) || jsonb_build_object('overtime', v_cue = 'time'),
               'alert', jsonb_build_object('title', v_title, 'body', d ->> 'title', 'sound', v_sound))),
             concat_ws('|', t.id, d ->> 'phase_key', v_cue, floor(extract(epoch from v_due))::bigint),
             v_due - interval '0.5 seconds', v_cue, v_due, d ->> 'phase_key'
      from public.live_push_targets t
      where t.live_session_id = r.id and t.kind = 'live_activity' and t.disabled_at is null
      on conflict (dedupe_key) do nothing;
      get diagnostics v_added = row_count;
      v_count := v_count + v_added;

      -- Everyone else: the notification, as before.
      insert into public.live_push_outbox (target_id, push_type, payload, dedupe_key, not_before, cue, cue_due, phase_key)
      select t.id, 'alert',
             jsonb_build_object('aps', jsonb_build_object(
               'alert', jsonb_build_object('title', v_title, 'body', d ->> 'title'),
               'sound', v_sound,
               'interruption-level', 'time-sensitive',
               'thread-id', r.id::text)),
             concat_ws('|', t.id, d ->> 'phase_key', v_cue, floor(extract(epoch from v_due))::bigint),
             v_due - interval '0.5 seconds', v_cue, v_due, d ->> 'phase_key'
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
revoke all on function public.live_push_enqueue_due_alerts() from public, anon, authenticated;

create or replace function public.live_push_claim(p_limit int default 100)
returns table (id bigint, push_type text, payload jsonb, device_token text, environment text, target_id uuid)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  update public.live_push_outbox o set claimed_at = now(), error = 'expired'
  where o.claimed_at is null and o.created_at < now() - interval '45 seconds';
  -- A cue that no longer fits the clock: paused, time added, moved on, ended.
  update public.live_push_outbox o set claimed_at = now(), error = 'stale'
  where o.claimed_at is null and o.cue is not null and o.not_before <= now()
    and not exists (
      select 1 from public.live_push_targets t
      join public.practice_live_sessions ls on ls.id = t.live_session_id
      cross join lateral (select public.live_session_display(ls.id) as v) d
      where t.id = o.target_id and ls.status = 'active' and ls.paused_at is null
        and d.v ->> 'phase_key' = o.phase_key
        and (d.v ->> 'phase_end')::timestamptz - case o.cue when 'warning' then interval '120 seconds' else interval '0' end = o.cue_due);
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

-- Milliseconds until the next queued cue should go out, if one is close.
create or replace function public.live_push_next_wait()
returns int
language sql
security definer
set search_path to 'public'
as $$
  select greatest(0, ceil(extract(epoch from min(not_before) - clock_timestamp()) * 1000))::int
  from public.live_push_outbox
  where claimed_at is null and not_before < clock_timestamp() + interval '10 seconds'
  having min(not_before) is not null;
$$;
revoke all on function public.live_push_next_wait() from public, anon, authenticated;
grant execute on function public.live_push_next_wait() to service_role;
