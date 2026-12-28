-- 20261228000000: each coach's own warning time, and the test reminder.
begin;
select plan(13);

insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes) values
  ('e9000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 0, 'activity', 'Warmup', 10);
insert into public.practice_live_sessions (id, practice_id, controller_user_id, current_practice_activity_id, current_phase_started_at, setup_confirmed_at)
values ('eb000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        'e9000000-0000-0000-0000-000000000001', now(), now());
insert into public.live_push_targets (live_session_id, user_id, kind, device_token, environment)
values ('eb000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'alert', repeat('ab', 32), 'sandbox'),
       ('eb000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000002', 'alert', repeat('cd', 32), 'sandbox');

create function pg_temp.queue_at(p_secs numeric) returns int language plpgsql as $$
begin
  delete from public.live_push_outbox;
  update public.practice_live_sessions set current_phase_started_at = now() - make_interval(secs => 600 - p_secs)
  where id = 'eb000000-0000-0000-0000-000000000001';
  return public.live_push_enqueue_due_alerts();
end $$;
create function pg_temp.sent() returns bigint language sql as $$ select count(*) from public.live_push_claim(100) c join public.live_push_outbox o on o.id = c.id where o.cue is not null $$;

select is(pg_temp.queue_at(125), 2, 'unchanged: both coaches are warned at two minutes');

set local role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', true);
select ok(public.set_my_reminder_setting('live_warning', true, 4), 'a coach chooses four minutes');
select throws_ok($$select public.set_my_reminder_setting('live_warning', true, 9)$$, '23514', null, 'but not nine');
reset role;

select is(pg_temp.queue_at(245), 1, 'at four minutes, one warning');
select is((select payload #>> '{aps,alert,title}' from public.live_push_outbox), 'Four minutes left', 'which says so');
update public.live_push_outbox set not_before = now();
select is(pg_temp.sent(), 1::bigint, 'and is sent');
select is(pg_temp.queue_at(125), 1, 'at two minutes, only the other coach');

select pg_temp.queue_at(245);
insert into public.coach_reminder_settings (user_id, kind, enabled, lead_minutes) values ('a0000000-0000-0000-0000-000000000001', 'live_warning', false, 4)
on conflict (user_id, kind) do update set enabled = false;
update public.live_push_outbox set not_before = now();
select is(pg_temp.sent(), 0::bigint, 'switched off in those seconds: not sent');
select is(pg_temp.queue_at(245), 0, 'switched off: no warning');
select is(pg_temp.queue_at(5), 2, 'Time still goes to both');

-- The test reminder.
set local role anon;
select throws_ok($$select public.send_my_test_reminder()$$, '42501', null, 'signed out: no test reminder');
reset role;
insert into public.device_push_tokens (user_id, device_token, environment) values ('a0000000-0000-0000-0000-000000000001', repeat('ef', 32), 'sandbox');
set local role authenticated;
select is(public.send_my_test_reminder(), 1, 'a coach sends one to their own device');
reset role;
select is((select count(*)::int from public.reminder_push_outbox where kind = 'test'), 1, 'and only there');

select * from finish();
rollback;
