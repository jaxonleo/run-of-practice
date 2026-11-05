-- 20261107000000: live_session_start ("Run Practice" from Practice Setup in
-- one call) and the timed sweep leaving sessions in setup alone.
begin;
select plan(17);

-- Team A gets two more players (three in all) and a plan that opens with a
-- two-station block nobody assigned yet.
insert into public.players (id, team_id, first_name, last_name) values
  ('c0000000-0000-0000-0000-0000000000a2', 'b0000000-0000-0000-0000-000000000001', 'Player', 'A2'),
  ('c0000000-0000-0000-0000-0000000000a3', 'b0000000-0000-0000-0000-000000000001', 'Player', 'A3');
insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes) values
  ('f6000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 0, 'station_block', 'Stations', null),
  ('f6000000-0000-0000-0000-000000000002', 'e0000000-0000-0000-0000-000000000001', 1, 'activity', 'Scrimmage-ish', 10);
insert into public.station_blocks (id, practice_activity_id, rotate, station_duration_seconds, transition_duration_seconds)
values ('f7000000-0000-0000-0000-000000000001', 'f6000000-0000-0000-0000-000000000001', true, 600, 60);
insert into public.stations (station_block_id, position, name) values
  ('f7000000-0000-0000-0000-000000000001', 0, 'Station 1'),
  ('f7000000-0000-0000-0000-000000000001', 1, 'Station 2');
-- In Practice Setup: two of three players marked present; the block opens
-- on its intro (in_block_intro), as start_or_join_live_session leaves it.
insert into public.practice_live_sessions (id, practice_id, controller_user_id, current_practice_activity_id, in_block_intro,
                                           current_phase_started_at, setup_present_player_ids)
values ('f8000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        'f6000000-0000-0000-0000-000000000001', true, now() - interval '30 minutes',
        array['c0000000-0000-0000-0000-000000000001', 'c0000000-0000-0000-0000-0000000000a2']::uuid[]);

select is(public.live_session_run_timed_advances(), 0, 'the sweep leaves a session in setup alone');
select is((select version from public.practice_live_sessions where id = 'f8000000-0000-0000-0000-000000000001'), 1, 'and it is untouched');

select set_config('test.op', gen_random_uuid()::text, false);
set local role authenticated;

select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', true);
select throws_ok($$ select public.live_session_start('f8000000-0000-0000-0000-000000000001', 1, gen_random_uuid()) $$,
                 '42501', 'live session not found', 'a coach on another team cannot start it');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', true);
select throws_ok($$ select public.live_session_start('f8000000-0000-0000-0000-000000000001', 1, gen_random_uuid()) $$,
                 '42501', 'only the controlling coach can do that', 'a non-controlling assistant cannot start it');

select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', true);
select is(public.live_session_start('f8000000-0000-0000-0000-000000000001', 7, gen_random_uuid()) ->> 'status', 'stale',
          'a stale version is refused');
select is(public.live_session_start('f8000000-0000-0000-0000-000000000001', 1, current_setting('test.op')::uuid) ->> 'status', 'ok',
          'the controller starts the practice');
select is(public.live_session_start('f8000000-0000-0000-0000-000000000001', 1, current_setting('test.op')::uuid) ->> 'status', 'duplicate',
          'a retry of the same start is a duplicate');
select is(public.live_session_start('f8000000-0000-0000-0000-000000000001', null, gen_random_uuid()) ->> 'status', 'duplicate',
          'a second start (another device) is a duplicate too');
reset role;
select set_config('request.jwt.claim.sub', '', true);

select ok((select setup_confirmed_at is not null and version = 2 and in_block_intro and current_rotation_number = 0
             and current_practice_activity_id = 'f6000000-0000-0000-0000-000000000001'
           from public.practice_live_sessions where id = 'f8000000-0000-0000-0000-000000000001'),
          'setup is confirmed, on the first activity''s intro');
select ok((select current_phase_started_at > now() - interval '1 minute' from public.practice_live_sessions
           where id = 'f8000000-0000-0000-0000-000000000001'), 'its clock starts now');
select is((select count(*)::int from public.session_operations
           where session_id = 'f8000000-0000-0000-0000-000000000001' and action_type = 'start_practice'), 1, 'one start operation');
select is((select count(*)::int from public.session_attendance where session_id = 'f8000000-0000-0000-0000-000000000001'), 3,
          'attendance covers the whole roster');
select is((select status from public.session_attendance where session_id = 'f8000000-0000-0000-0000-000000000001'
           and player_id = 'c0000000-0000-0000-0000-0000000000a3'), 'absent', 'the unchecked player is absent');
select is((select count(*)::int from public.session_groups where session_id = 'f8000000-0000-0000-0000-000000000001'
           and practice_activity_id = 'f6000000-0000-0000-0000-000000000001' and station_id is null), 2, 'one group per station');
select is((select array_agg(m.player_id order by m.player_id) from public.session_group_members m
           join public.session_groups g on g.id = m.group_id where g.session_id = 'f8000000-0000-0000-0000-000000000001'),
          array['c0000000-0000-0000-0000-000000000001', 'c0000000-0000-0000-0000-0000000000a2']::uuid[],
          'an unassigned block gets the present players spread across it');
select is((select count(*)::int from public.session_activity_log where session_id = 'f8000000-0000-0000-0000-000000000001'), 0,
          'no activity log opens for a block (its stations log their own)');

-- Started, the intro now runs on the server clock like any other.
update public.practice_live_sessions set current_phase_started_at = now() - interval '10 minutes'
where id = 'f8000000-0000-0000-0000-000000000001';
select is(public.live_session_run_timed_advances(), 1, 'once started, the sweep advances the finished intro');

select * from finish();
rollback;
