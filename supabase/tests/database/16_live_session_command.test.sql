-- live_session_command (20261102000000): the shared server-side rules for
-- Next / Back / jump / pause / +-1m / auto-advance / end, walked through a
-- whole practice -- a drill, a rotating three-station block, a two-round
-- scrimmage and a closing drill -- as Coach A (the controller).
--
-- Everything runs in one transaction, so now() never moves: each step that
-- needs time to have passed backdates the phase start or the open log row
-- instead (a log row open under 3 seconds is deliberately dropped, not kept).
begin;
select plan(48);

insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes) values
  ('e1000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 0, 'activity', 'Warmup', 10),
  ('e1000000-0000-0000-0000-000000000002', 'e0000000-0000-0000-0000-000000000001', 1, 'station_block', 'Stations', null),
  ('e1000000-0000-0000-0000-000000000003', 'e0000000-0000-0000-0000-000000000001', 2, 'scrimmage', 'Scrimmage', 20),
  ('e1000000-0000-0000-0000-000000000004', 'e0000000-0000-0000-0000-000000000001', 3, 'activity', 'Cooldown', 5),
  ('e1000000-0000-0000-0000-000000000005', 'e0000000-0000-0000-0000-000000000001', 4, 'activity', 'Archived drill', 5);
update public.practice_activities set archived_at = now() where id = 'e1000000-0000-0000-0000-000000000005';
update public.practice_activities set scrimmage_config = '{"rounds": 2}' where id = 'e1000000-0000-0000-0000-000000000003';

insert into public.station_blocks (id, practice_activity_id, rotate, station_duration_seconds, transition_duration_seconds)
values ('e2000000-0000-0000-0000-000000000001', 'e1000000-0000-0000-0000-000000000002', true, 600, 60);
insert into public.stations (id, station_block_id, position, name) values
  ('e3000000-0000-0000-0000-000000000001', 'e2000000-0000-0000-0000-000000000001', 0, 'Station 1'),
  ('e3000000-0000-0000-0000-000000000002', 'e2000000-0000-0000-0000-000000000001', 1, 'Station 2'),
  ('e3000000-0000-0000-0000-000000000003', 'e2000000-0000-0000-0000-000000000001', 2, 'Station 3');

insert into public.practice_live_sessions (id, practice_id, controller_user_id, current_practice_activity_id, current_phase_started_at)
values ('e4000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        'e1000000-0000-0000-0000-000000000001', now() - interval '5 minutes');
insert into public.session_activity_log (session_id, practice_activity_id, started_at, present_player_ids, logged_by)
values ('e4000000-0000-0000-0000-000000000001', 'e1000000-0000-0000-0000-000000000001', now() - interval '5 minutes', '{}', 'a0000000-0000-0000-0000-000000000001');
insert into public.session_attendance (session_id, player_id, status, marked_by)
values ('e4000000-0000-0000-0000-000000000001', 'c0000000-0000-0000-0000-000000000001', 'present', 'a0000000-0000-0000-0000-000000000001');

-- Runs a command at the session's current version; returns the status.
select set_config('test.sid', 'e4000000-0000-0000-0000-000000000001', false);
create function pg_temp.cmd(p_command text, p_args jsonb default '{}', p_op uuid default gen_random_uuid())
returns text language sql as $$
  select public.live_session_command(
    current_setting('test.sid')::uuid,
    (select version from public.practice_live_sessions where id = current_setting('test.sid')::uuid),
    p_op, p_command, p_args) ->> 'status';
$$;
create function pg_temp.ls() returns public.practice_live_sessions language sql as $$
  select * from public.practice_live_sessions where id = current_setting('test.sid')::uuid;
$$;
create function pg_temp.open_log() returns text language sql as $$
  select coalesce(sal.station_id::text, sal.practice_activity_id::text, 'none')
  from (select 1) one
  left join public.session_activity_log sal
    on sal.session_id = current_setting('test.sid')::uuid and sal.ended_at is null;
$$;
-- Ages every log row and the current phase, standing in for time passing.
create function pg_temp.wait(p_secs int) returns void language sql as $$
  update public.session_activity_log set started_at = started_at - make_interval(secs => p_secs)
    where session_id = current_setting('test.sid')::uuid;
  update public.practice_live_sessions set current_phase_started_at = current_phase_started_at - make_interval(secs => p_secs)
    where id = current_setting('test.sid')::uuid;
$$;
grant execute on all functions in schema pg_temp to authenticated;

set local role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', true);

-- Drill -> station block intro
select is(pg_temp.cmd('advance'), 'ok', 'advance from the warmup succeeds');
select is((pg_temp.ls()).current_practice_activity_id, 'e1000000-0000-0000-0000-000000000002'::uuid, 'advance enters the station block');
select ok((pg_temp.ls()).in_block_intro, 'a station block opens on its intro screen');
select is(pg_temp.open_log(), 'none', 'the warmup log is closed and no log opens for a block intro');
select is((select present_player_ids from public.session_activity_log where practice_activity_id = 'e1000000-0000-0000-0000-000000000001'),
          '{}'::uuid[], 'the warmup log row was closed, not dropped');

-- Auto-advance only once the intro (transition length, 60s) has run out
select is(pg_temp.cmd('auto_advance'), 'not_due', 'auto-advance is refused before the intro timer is up');
select pg_temp.wait(61);
select is(pg_temp.cmd('auto_advance'), 'ok', 'auto-advance runs once the intro timer is up');
select ok(not (pg_temp.ls()).in_block_intro and (pg_temp.ls()).current_rotation_number = 0, 'auto-advance starts rotation 1');
select is(pg_temp.open_log(), 'e3000000-0000-0000-0000-000000000001', 'rotation 1 opens a log row for station 1');
select is((select present_player_ids from public.session_activity_log where station_id = 'e3000000-0000-0000-0000-000000000001'),
          array['c0000000-0000-0000-0000-000000000001']::uuid[], 'the new log row records the present players');

-- Rotation -> transition -> rotation
select pg_temp.wait(30);
select is(pg_temp.cmd('advance'), 'ok', 'advance from rotation 1');
select ok((pg_temp.ls()).in_transition, 'with a transition length, advance enters the transition first');
select is(pg_temp.open_log(), 'none', 'no log row is open during a transition');
select is(pg_temp.cmd('auto_advance'), 'not_due', 'the transition does not auto-advance early');
select pg_temp.wait(60);
select is(pg_temp.cmd('auto_advance'), 'ok', 'the transition auto-advances when its timer is up');
select ok((pg_temp.ls()).current_rotation_number = 1 and not (pg_temp.ls()).in_transition, 'auto-advance lands on rotation 2');
select is(pg_temp.open_log(), 'e3000000-0000-0000-0000-000000000002', 'rotation 2 logs station 2');

-- Back, stale versions, duplicate operations
select pg_temp.wait(30);
select is(pg_temp.cmd('go_back', '{}', 'e5000000-0000-0000-0000-000000000001'), 'ok', 'back from rotation 2');
select is((pg_temp.ls()).current_rotation_number, 0, 'back returns to rotation 1');
select is(pg_temp.cmd('go_back', '{}', 'e5000000-0000-0000-0000-000000000001'), 'duplicate', 'a retried operation id is not applied twice');
select is((pg_temp.ls()).current_rotation_number, 0, 'the duplicate left the rotation alone');
select is(public.live_session_command('e4000000-0000-0000-0000-000000000001', 1, gen_random_uuid(), 'advance') ->> 'status',
          'stale', 'an out-of-date version is refused');
select is((pg_temp.ls()).current_rotation_number, 0, 'the stale command changed nothing');

-- Through the rest of the block into the scrimmage
select pg_temp.wait(30);
select pg_temp.cmd('advance') is not null as stepped; -- transition
select pg_temp.cmd('advance') is not null as stepped; -- rotation 2
select pg_temp.cmd('advance') is not null as stepped; -- transition
select pg_temp.wait(30);
select is(pg_temp.cmd('advance'), 'ok', 'advance into the last rotation');
select is((pg_temp.ls()).current_rotation_number, 2, 'rotation 3 is the last station');
select pg_temp.wait(30);
select is(pg_temp.cmd('advance'), 'ok', 'advance past the last station');
select is((pg_temp.ls()).current_practice_activity_id, 'e1000000-0000-0000-0000-000000000003'::uuid, 'the scrimmage comes next');
select ok((pg_temp.ls()).in_block_intro, 'a scrimmage opens on its intro screen');
select is(pg_temp.open_log(), 'e1000000-0000-0000-0000-000000000003', 'the scrimmage log opens on entry');

-- Scrimmage: intro (45s) -> rounds, keeping the one log row open
select pg_temp.wait(46);
select is(pg_temp.cmd('auto_advance'), 'ok', 'the scrimmage intro auto-advances after 45 seconds');
select is(pg_temp.open_log(), 'e1000000-0000-0000-0000-000000000003', 'leaving the scrimmage intro keeps its log row open');
select is(pg_temp.cmd('advance'), 'ok', 'advance to round 2');
select is((pg_temp.ls()).scrimmage_round_idx, 1, 'round steps move scrimmage_round_idx');

-- Pause, resume, +1m
select is(pg_temp.cmd('toggle_play'), 'ok', 'pause');
select ok((pg_temp.ls()).paused_at is not null, 'pause sets paused_at');
select pg_temp.cmd('toggle_play') is not null as stepped;
select pg_temp.cmd('nudge', '{"delta_seconds": -60}') is not null as stepped;
select is((pg_temp.ls()).total_paused_seconds, 60, '+1m stores the extra minute as extra paused time');

-- Only the controller drives; other teams cannot touch it at all
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000003', true);
select throws_ok($$ select pg_temp.cmd('advance') $$, '42501', 'only the controlling coach can do that', 'a non-controlling assistant cannot advance');
select is(pg_temp.cmd('auto_advance'), 'not_due', 'any coach on the team may ask for an auto-advance');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', true);
select throws_ok($$ select public.live_session_command('e4000000-0000-0000-0000-000000000001', null, gen_random_uuid(), 'auto_advance') $$,
                 '42501', 'live session not found', 'a coach on another team cannot reach the session');
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', true);

-- Last scrimmage round -> cooldown -> end of practice (the archived drill is skipped)
select pg_temp.wait(30);
select pg_temp.cmd('advance') is not null as stepped;
select is((pg_temp.ls()).current_practice_activity_id, 'e1000000-0000-0000-0000-000000000004'::uuid, 'after the last round comes the cooldown');
select pg_temp.wait(30);
select is(pg_temp.cmd('advance'), 'ok', 'advance past the last activity');
select is((pg_temp.ls()).status, 'completed', 'advancing past the last activity completes the practice');
select is(pg_temp.cmd('advance'), 'noop', 'a finished practice ignores further commands');

-- A second run of the same practice: jump straight to a drill, then abort
reset role;
insert into public.practice_live_sessions (id, practice_id, controller_user_id, current_practice_activity_id, current_phase_started_at)
values ('e4000000-0000-0000-0000-000000000002', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        'e1000000-0000-0000-0000-000000000001', now() - interval '1 minute');
select set_config('test.sid', 'e4000000-0000-0000-0000-000000000002', false);
set local role authenticated;
select is(pg_temp.cmd('jump_to', '{"activity_id": "e1000000-0000-0000-0000-000000000004"}'), 'ok', 'jump to the cooldown');
select is((pg_temp.ls()).current_practice_activity_id, 'e1000000-0000-0000-0000-000000000004'::uuid, 'jump lands on the chosen activity');
select throws_ok($$ select pg_temp.cmd('jump_to', '{"activity_id": "e1000000-0000-0000-0000-000000000005"}') $$,
                 '22023', 'activity is not part of this practice', 'an archived activity cannot be jumped to');
select pg_temp.wait(30);
select is(pg_temp.cmd('end', '{"status": "abandoned"}'), 'ok', 'abort the practice');
select ok((pg_temp.ls()).status = 'abandoned' and pg_temp.open_log() = 'none', 'abort ends the run and closes its log row');

reset role;
select * from finish();
rollback;
