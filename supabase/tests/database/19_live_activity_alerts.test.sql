-- 20261105000000: cues go through the Live Activity (an alerting update that
-- also flips the clock to overtime at Time) for coaches who have one, and as
-- notifications only for coaches who don't.
begin;
select plan(9);

insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes) values
  ('ee000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 0, 'activity', 'Warmup', 10);
insert into public.practice_live_sessions (id, practice_id, controller_user_id, current_practice_activity_id, current_phase_started_at, setup_confirmed_at)
values ('ef000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        'ee000000-0000-0000-0000-000000000001', now() - interval '8 minutes 5 seconds', now() - interval '10 minutes');
-- Coach A has both a Live Activity and alerts; the assistant has alerts only.
insert into public.live_push_targets (live_session_id, user_id, kind, device_token, environment) values
  ('ef000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'alert', repeat('a1', 32), 'sandbox'),
  ('ef000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'live_activity', repeat('b1', 40), 'sandbox'),
  ('ef000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000004', 'alert', repeat('c1', 32), 'sandbox');

create function pg_temp.sent(p_type text, p_user text) returns bigint language sql as $$
  select count(*) from public.live_push_outbox o join public.live_push_targets t on t.id = o.target_id
  where o.push_type = p_type and t.user_id = p_user::uuid;
$$;
create function pg_temp.last_la() returns jsonb language sql as $$
  select payload -> 'aps' from public.live_push_outbox where push_type = 'liveactivity' order by id desc limit 1;
$$;

-- Two minutes left (1:55 left)
select is(public.live_push_enqueue_due_alerts(), 2, 'one cue per coach');
select is(pg_temp.sent('liveactivity', 'a0000000-0000-0000-0000-000000000001'), 1::bigint, 'the coach with a Live Activity gets it there');
select is(pg_temp.sent('alert', 'a0000000-0000-0000-0000-000000000001'), 0::bigint, 'and no separate notification');
select is(pg_temp.sent('alert', 'a0000000-0000-0000-0000-000000000004'), 1::bigint, 'the coach without one gets the notification');
select is(pg_temp.last_la() -> 'alert', '{"title": "Two minutes left", "body": "Warmup", "sound": "beep.wav"}'::jsonb, 'the update carries the alert');
select is((pg_temp.last_la() -> 'content-state' ->> 'overtime')::boolean, false, 'not overtime yet');

-- Time (3 seconds past the end)
update public.practice_live_sessions set current_phase_started_at = now() - interval '10 minutes 3 seconds'
  where id = 'ef000000-0000-0000-0000-000000000001';
select is(public.live_push_enqueue_due_alerts(), 2, 'Time goes to both coaches');
select is(pg_temp.last_la() -> 'alert' ->> 'title', 'Time', 'the Live Activity gets the Time alert');
select is((pg_temp.last_la() -> 'content-state' ->> 'overtime')::boolean, true, 'and its clock switches to overtime');

select * from finish();
rollback;
