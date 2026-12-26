-- 20261104000000: server-sent alerts and Live Activity updates. The point of
-- the server doing it: an alert reflects the session as it is when it's due,
-- whatever another coach changed after the phone locked.
--
-- now() is fixed inside the transaction, so "time passing" is done by moving
-- current_phase_started_at back.
begin;
select plan(30);

insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes) values
  ('e9000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 0, 'activity', 'Warmup', 10),
  ('e9000000-0000-0000-0000-000000000002', 'e0000000-0000-0000-0000-000000000001', 1, 'station_block', 'Skill Stations', null);
insert into public.station_blocks (id, practice_activity_id, rotate, station_duration_seconds, transition_duration_seconds)
values ('ea000000-0000-0000-0000-000000000001', 'e9000000-0000-0000-0000-000000000002', true, 600, 60);
insert into public.stations (station_block_id, position, name) values
  ('ea000000-0000-0000-0000-000000000001', 0, 'Ball Handling'),
  ('ea000000-0000-0000-0000-000000000001', 1, 'Shooting');
insert into public.practice_live_sessions (id, practice_id, controller_user_id, current_practice_activity_id, current_phase_started_at, setup_confirmed_at)
values ('eb000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        'e9000000-0000-0000-0000-000000000001', now() - interval '7 minutes', now() - interval '10 minutes');

create temporary table tok (t uuid);
grant all on tok to anon, authenticated;
set local role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', true);
insert into tok select public.create_live_control_token('eb000000-0000-0000-0000-000000000001');
reset role;

-- Helpers
create function pg_temp.at_remaining(p_secs int) returns void language sql as $$
  update public.practice_live_sessions
  set current_phase_started_at = now() - make_interval(secs => 600 + total_paused_seconds - p_secs)
  where id = 'eb000000-0000-0000-0000-000000000001';
$$;
create function pg_temp.alerts() returns bigint language sql as $$
  select count(*) from public.live_push_outbox where push_type = 'alert';
$$;
create function pg_temp.last_alert() returns jsonb language sql as $$
  select payload -> 'aps' -> 'alert' from public.live_push_outbox where push_type = 'alert' order by id desc limit 1;
$$;
create function pg_temp.last_la() returns jsonb language sql as $$
  select payload -> 'aps' from public.live_push_outbox where push_type = 'liveactivity' order by id desc limit 1;
$$;

-- Registering (anon key + control token)
set local role anon;
select ok(public.live_control_register_push((select t from tok), 'alert', repeat('ab', 32), 'sandbox'), 'a device registers for alerts with the control token');
select ok(public.live_control_register_push((select t from tok), 'alert', repeat('ab', 32), 'sandbox'), 'registering the same device again is fine');
select throws_ok($$ select public.live_control_register_push(gen_random_uuid(), 'alert', repeat('cd', 32), 'sandbox') $$,
                 '42501', 'invalid control token', 'an unknown control token cannot register');
select throws_ok($$ select public.live_control_register_push((select t from tok), 'alert', 'not-a-token', 'sandbox') $$,
                 '23514', null, 'a malformed device token is refused');
select throws_ok($$ select * from public.live_push_targets $$, '42501', null, 'push targets cannot be listed');
reset role;
select is((select count(*) from public.live_push_targets), 1::bigint, 'one target row for the device');

-- Two minutes left
select pg_temp.at_remaining(180);
select is(public.live_push_enqueue_due_alerts(), 0, 'nothing at 3:00 left');
select pg_temp.at_remaining(115);
select is(public.live_push_enqueue_due_alerts(), 1, 'the two-minute alert is queued at 1:55 left');
select is(pg_temp.last_alert(), '{"title": "Two minutes left", "body": "Warmup"}'::jsonb, 'it names the drill');
select is(public.live_push_enqueue_due_alerts(), 0, 'the next sweep does not send it again');

-- Another coach adds a minute: the alert follows the new end
update public.practice_live_sessions set total_paused_seconds = total_paused_seconds + 60 where id = 'eb000000-0000-0000-0000-000000000001';
select is(public.live_push_enqueue_due_alerts(), 0, 'after +1m (2:55 left) nothing is due');
select pg_temp.at_remaining(118);
select is(public.live_push_enqueue_due_alerts(), 1, 'the two-minute alert comes again at the new 2:00');

-- Paused: nothing goes out
update public.practice_live_sessions set paused_at = now() where id = 'eb000000-0000-0000-0000-000000000001';
select pg_temp.at_remaining(-5);
select is(public.live_push_enqueue_due_alerts(), 0, 'a paused session gets no alerts, even past its end');
update public.practice_live_sessions set paused_at = null where id = 'eb000000-0000-0000-0000-000000000001';

-- Time
select is(public.live_push_enqueue_due_alerts(), 1, 'Time is queued just after the end');
select is(pg_temp.last_alert() ->> 'title', 'Time', 'and it is the Time alert');
select is(public.live_push_enqueue_due_alerts(), 0, 'and only once');
select pg_temp.at_remaining(-45);
select is(public.live_push_enqueue_due_alerts(), 0, 'nothing is sent long after the end');

-- Another coach takes a minute off and jumps past the two-minute mark
update public.practice_live_sessions set total_paused_seconds = 0, current_phase_started_at = now() - interval '7 minutes 30 seconds'
  where id = 'eb000000-0000-0000-0000-000000000001';
select is(public.live_push_enqueue_due_alerts(), 0, 'at 2:30 left nothing is due');
update public.practice_live_sessions set total_paused_seconds = total_paused_seconds - 60 where id = 'eb000000-0000-0000-0000-000000000001';
select is(public.live_push_enqueue_due_alerts(), 1, 'after -1m (1:30 left) the two-minute alert still goes out');

-- Lock screen updates
set local role anon;
select ok(public.live_control_register_push((select t from tok), 'live_activity', repeat('ef', 40), 'sandbox'), 'the Live Activity registers its push token');
select is((public.live_control_command((select t from tok),
          (public.live_control_state((select t from tok)) -> 'session' ->> 'version')::int, gen_random_uuid(), 'advance')) ->> 'status',
          'ok', 'Next moves to the station block');
reset role;
select is(pg_temp.last_la() ->> 'event', 'update', 'the change queues a Live Activity update');
select is(pg_temp.last_la() -> 'content-state' ->> 'phaseLabel', 'Introduce stations', 'with the new phase label');
select is(pg_temp.last_la() -> 'content-state' ->> 'title', 'Skill Stations', 'and title');
select ok((pg_temp.last_la() -> 'content-state' ->> 'phaseEnd')::float
            - (pg_temp.last_la() -> 'content-state' ->> 'phaseStart')::float = 60,
          'phase start and end are Swift dates one intro (60s) apart');
select ok(abs((pg_temp.last_la() -> 'content-state' ->> 'phaseEnd')::float - public.swift_date(now() + interval '60 seconds')) < 1,
          'phaseEnd is seconds since 2001, as Swift decodes a Date');

-- The Edge Function's side: claim once, report, dead tokens disabled
create temporary table last_alert_id as select max(id) as id from public.live_push_outbox where push_type = 'alert';
grant select on last_alert_id to service_role;
set local role service_role;
-- The clock has moved on since the four alerts were queued, so only the Live
-- Activity update is still true (20261226000200).
select is((select count(*) from public.live_push_claim(100)), 1::bigint, 'the sender claims what still fits the clock');
select is((select count(*) from public.live_push_claim(100)), 0::bigint, 'and a second drain gets nothing');
select public.live_push_report((select id from last_alert_id), false, 'BadDeviceToken', true);
reset role;
select ok((select disabled_at is not null from public.live_push_targets where kind = 'alert'), 'a dead device token is disabled');

-- Ending the practice ends the Live Activity
update public.practice_live_sessions set status = 'completed', ended_at = now(), version = version + 1
  where id = 'eb000000-0000-0000-0000-000000000001';
select is(pg_temp.last_la() ->> 'event', 'end', 'finishing the practice queues a Live Activity end');

select * from finish();
rollback;
