-- 20261103000000: practice-scoped control tokens (what the Apple Watch and the
-- native live screen use instead of the coach's hourly sign-in) and the cron
-- sweep that advances finished transitions/intros with every screen closed.
begin;
select plan(20);

insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes) values
  ('e6000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 0, 'activity', 'Warmup', 10),
  ('e6000000-0000-0000-0000-000000000002', 'e0000000-0000-0000-0000-000000000001', 1, 'station_block', 'Stations', null);
insert into public.station_blocks (id, practice_activity_id, rotate, station_duration_seconds, transition_duration_seconds)
values ('e7000000-0000-0000-0000-000000000001', 'e6000000-0000-0000-0000-000000000002', true, 600, 60);
insert into public.stations (station_block_id, position, name) values
  ('e7000000-0000-0000-0000-000000000001', 0, 'Station 1'),
  ('e7000000-0000-0000-0000-000000000001', 1, 'Station 2');
-- Live, on the block's intro, which ran out minutes ago.
insert into public.practice_live_sessions (id, practice_id, controller_user_id, current_practice_activity_id, in_block_intro, current_phase_started_at, setup_confirmed_at)
values ('e8000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        'e6000000-0000-0000-0000-000000000002', true, now() - interval '5 minutes', now() - interval '10 minutes');

create temporary table tokens (who text primary key, token uuid);
grant all on tokens to anon, authenticated;

-- Creating tokens (signed in)
set local role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', true);
insert into tokens select 'head', public.create_live_control_token('e8000000-0000-0000-0000-000000000001');
select isnt((select token from tokens where who = 'head'), null, 'the controlling coach gets a control token');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000004', true);
insert into tokens select 'assistant', public.create_live_control_token('e8000000-0000-0000-0000-000000000001');
select isnt((select token from tokens where who = 'assistant'), null, 'an assistant on the team gets one too');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', true);
select throws_ok($$ select public.create_live_control_token('e8000000-0000-0000-0000-000000000001') $$,
                 '42501', 'live session not found', 'a coach on another team cannot get one');
reset role;

-- Using them with only the anon key
set local role anon;
select throws_ok($$ select public.create_live_control_token('e8000000-0000-0000-0000-000000000001') $$,
                 '42501', null, 'creating a token needs a signed-in coach');
select throws_ok($$ select * from public.live_control_tokens $$, '42501', null, 'tokens cannot be listed');
select is((public.live_control_state((select token from tokens where who = 'head')) -> 'session' ->> 'id'),
          'e8000000-0000-0000-0000-000000000001', 'the token reads its session');
select is(jsonb_array_length(public.live_control_state((select token from tokens where who = 'head')) -> 'activities'),
          2, 'the token reads the live plan');
select is(jsonb_array_length(public.live_control_state((select token from tokens where who = 'head')) -> 'activities' -> 1 -> 'station_blocks' -> 'stations'),
          2, 'station blocks come with their stations');
select is(public.live_control_state((select token from tokens where who = 'head')) ->> 'team_name', 'Test Team A', 'and the team name');
select throws_ok($$ select public.live_control_state(gen_random_uuid()) $$, '42501', 'invalid control token', 'an unknown token is refused');
select is(public.live_control_command((select token from tokens where who = 'head'),
            (public.live_control_state((select token from tokens where who = 'head')) -> 'session' ->> 'version')::int,
            gen_random_uuid(), 'toggle_play') ->> 'status', 'ok', 'the controller can pause with the token');
select throws_ok($$ select public.live_control_command((select token from tokens where who = 'assistant'), null, gen_random_uuid(), 'advance') $$,
                 '42501', 'only the controlling coach can do that', 'a non-controlling coach''s token cannot advance');
reset role;

-- The cron sweep
update public.practice_live_sessions set paused_at = now() - interval '1 minute' where id = 'e8000000-0000-0000-0000-000000000001';
select is(public.live_session_run_timed_advances(), 0, 'a paused session is left alone');
update public.practice_live_sessions set paused_at = null, total_paused_seconds = 0 where id = 'e8000000-0000-0000-0000-000000000001';
select is(public.live_session_run_timed_advances(), 1, 'a finished intro is advanced');
select ok((select not in_block_intro and current_rotation_number = 0 from public.practice_live_sessions where id = 'e8000000-0000-0000-0000-000000000001'),
          'the sweep started rotation 1');
select is(public.live_session_run_timed_advances(), 0, 'a running rotation is not timed, so nothing moves');
update public.practice_live_sessions set in_transition = true, current_phase_started_at = now() - interval '61 seconds'
  where id = 'e8000000-0000-0000-0000-000000000001';
select is(public.live_session_run_timed_advances(), 1, 'a finished transition is advanced');
select is((select current_rotation_number from public.practice_live_sessions where id = 'e8000000-0000-0000-0000-000000000001'),
          1, 'the sweep moved to rotation 2');
select is((select string_agg(action_type, ',' order by created_at) from public.session_operations where session_id = 'e8000000-0000-0000-0000-000000000001'),
          'toggle_play,auto_advance,auto_advance', 'sweep moves are logged like any auto_advance');

-- Revoked tokens stop working
update public.live_control_tokens set revoked_at = now();
set local role anon;
select throws_ok($$ select public.live_control_state((select token from tokens where who = 'head')) $$, '42501', 'invalid control token', 'a revoked token is refused');
reset role;

select * from finish();
rollback;
