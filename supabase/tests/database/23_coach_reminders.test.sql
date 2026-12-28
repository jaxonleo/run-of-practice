-- 20261115000000: coach reminders. now() is fixed inside the transaction, so
-- "time passing" is done by moving the practice's scheduled_at.
begin;
select plan(17);

-- Signed-out callers and outsiders get nothing.
set local role anon;
select throws_ok($$select public.register_device_push(repeat('ab', 32), 'sandbox')$$, '42501', null, 'signed out: cannot register a device');
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', true);
select ok(public.register_device_push(repeat('AB', 32), 'sandbox'), 'a coach registers a device');
select throws_ok($$select * from public.device_push_tokens$$, '42501', null, 'device tokens are not readable by coaches');
select throws_ok($$select * from public.reminder_push_outbox$$, '42501', null, 'the outbox is not readable by coaches');
select throws_ok($$select public.reminders_enqueue_due()$$, '42501', null, 'coaches cannot run the sweep');
select throws_ok($$select * from public.live_push_claim(1)$$, '42501', null, 'coaches cannot claim pushes');
select is(jsonb_array_length(public.get_my_reminder_settings()), 7, 'all seven reminder kinds have defaults');
reset role;

-- Only this practice is upcoming.
update public.practices set archived_at = now() where id <> 'e0000000-0000-0000-0000-000000000001';
delete from public.practice_activities where practice_id = 'e0000000-0000-0000-0000-000000000001';
create function pg_temp.starts_in(p interval) returns void language sql as $$
  update public.practices set status = 'scheduled', archived_at = null, scheduled_duration_minutes = 60, scheduled_at = now() + p
  where id = 'e0000000-0000-0000-0000-000000000001'
$$;
create function pg_temp.queued(p_kind text) returns int language sql as $$
  select count(*)::int from public.reminder_push_outbox where kind = p_kind
$$;

select pg_temp.starts_in('3 days');
select public.reminders_enqueue_due();
select is((select count(*)::int from public.reminder_push_outbox), 0, 'three days out: nothing is due');

select pg_temp.starts_in('20 hours');
select public.reminders_enqueue_due();
select is(pg_temp.queued('no_plan'), 1, 'inside a day with no plan: one no-plan reminder');
select is(pg_temp.queued('starts_soon'), 0, 'and no starts-soon yet');
select public.reminders_enqueue_due();
select is(pg_temp.queued('no_plan'), 1, 'a second sweep does not repeat it');

select pg_temp.starts_in('20 minutes');
select public.reminders_enqueue_due();
select is(pg_temp.queued('starts_soon'), 1, 'inside 30 minutes: starts soon');

select pg_temp.starts_in('-15 minutes');
select public.reminders_enqueue_due();
select is(pg_temp.queued('attendance'), 1, '15 minutes in with no attendance: attendance reminder');

-- Switched off means off.
delete from public.reminder_push_outbox;
set local role authenticated;
select ok(public.set_my_reminder_setting('starts_soon', false), 'a coach switches a reminder off');
reset role;
select pg_temp.starts_in('10 minutes');
select public.reminders_enqueue_due();
select is(pg_temp.queued('starts_soon'), 0, 'a switched-off reminder is not queued');

-- The sender sees reminder rows under negative ids.
select ok((select bool_and(id < 0) from public.live_push_claim(10) where payload -> 'rop' ->> 'kind' = 'no_plan'), 'claimed reminders have negative ids');

set local role authenticated;
select public.unregister_device_push(repeat('ab', 32));
reset role;
select is((select count(*)::int from public.device_push_tokens where device_token = repeat('ab', 32)), 0, 'signing out removes the device');

select * from finish();
rollback;
