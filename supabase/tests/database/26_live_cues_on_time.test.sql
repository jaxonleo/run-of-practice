-- 20261226000200: cues are queued a few seconds early, held until they are
-- due, and dropped if the clock changed in between.
--
-- now() is fixed inside the transaction, so "time passing" is done by moving
-- current_phase_started_at (and not_before with it).
begin;
select plan(17);

insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes) values
  ('e9000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 0, 'activity', 'Warmup', 10);
insert into public.practice_live_sessions (id, practice_id, controller_user_id, current_practice_activity_id, current_phase_started_at, setup_confirmed_at)
values ('eb000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        'e9000000-0000-0000-0000-000000000001', now(), now());
insert into public.live_push_targets (live_session_id, user_id, kind, device_token, environment)
values ('eb000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'live_activity', repeat('ab', 40), 'sandbox');

-- A queue with this many seconds left on the clock, and what a drain sends.
create function pg_temp.queue_at(p_secs numeric) returns int language plpgsql as $$
begin
  delete from public.live_push_outbox;
  update public.practice_live_sessions
  set paused_at = null, total_paused_seconds = 0, current_phase_started_at = now() - make_interval(secs => 600 - p_secs)
  where id = 'eb000000-0000-0000-0000-000000000001';
  return public.live_push_enqueue_due_alerts();
end $$;
create function pg_temp.sent() returns bigint language sql as $$ select count(*) from public.live_push_claim(100) c join public.live_push_outbox o on o.id = c.id where o.cue is not null $$;
create function pg_temp.why() returns text language sql as $$ select error from public.live_push_outbox where cue is not null order by id desc limit 1 $$;
-- Let the send time arrive.
create function pg_temp.due_now() returns void language sql as $$ update public.live_push_outbox set not_before = now() where cue is not null $$;

select is(pg_temp.queue_at(9), 0, 'nothing is queued 9 seconds before Time');
select is(pg_temp.queue_at(5), 1, 'Time is queued 5 seconds early');
select is((select not_before from public.live_push_outbox), now() + interval '4.5 seconds', 'to go out half a second before');
select is((select (payload #>> '{aps,content-state,overtime}')::boolean from public.live_push_outbox), true, 'with the lock-screen clock already set to overtime');
select ok(public.live_push_next_wait() between 1 and 4500, 'the sender is told how long to wait');
select is(pg_temp.sent(), 0::bigint, 'it is not sent early');
select pg_temp.due_now();
select is(pg_temp.sent(), 1::bigint, 'it is sent when its time comes');
select is(public.live_push_enqueue_due_alerts(), 0, 'and not queued twice');
select is(public.live_push_next_wait(), null, 'then there is nothing to wait for');

select pg_temp.queue_at(5);
update public.practice_live_sessions set paused_at = now() where id = 'eb000000-0000-0000-0000-000000000001';
select pg_temp.due_now();
select is(pg_temp.sent(), 0::bigint, 'a pause in those seconds stops it');
select is(pg_temp.why(), 'stale', 'and it is marked stale');

select pg_temp.queue_at(5);
update public.practice_live_sessions set total_paused_seconds = 60 where id = 'eb000000-0000-0000-0000-000000000001';
select pg_temp.due_now();
select is(pg_temp.sent(), 0::bigint, 'so does an added minute');

select pg_temp.queue_at(5);
update public.practice_live_sessions set status = 'completed', ended_at = now() where id = 'eb000000-0000-0000-0000-000000000001';
select pg_temp.due_now();
select is(pg_temp.sent(), 0::bigint, 'and so does ending the practice');
update public.practice_live_sessions set status = 'active', ended_at = null where id = 'eb000000-0000-0000-0000-000000000001';

select is(pg_temp.queue_at(125), 1, 'the two-minute cue is queued 5 seconds early');
select is((select (payload #>> '{aps,content-state,overtime}')::boolean from public.live_push_outbox), false, 'without overtime');
select pg_temp.due_now();
select is(pg_temp.sent(), 1::bigint, 'and sent');

select is(has_function_privilege('authenticated', 'public.live_push_next_wait()', 'execute'), false, 'coaches cannot call the sender''s function');

select * from finish();
rollback;
