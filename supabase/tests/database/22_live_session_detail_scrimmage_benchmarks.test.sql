-- 20261107000300: live_session_detail carries the scrimmage board (session
-- board over the plan's, names resolved) and the benchmarks to record.
begin;
select plan(10);

insert into public.team_staff (id, team_id, invite_email, first_name, last_name, role) values
  ('f9000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000001', 'pat@example.test', 'Pat', 'Coach', 'assistant_coach');
update public.players set jersey_number = '7' where id = 'c0000000-0000-0000-0000-000000000001';

insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes, scrimmage_config, scrimmage_rounds) values
  ('f6000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 0, 'scrimmage', 'Scrimmage', 30,
   '{"roundLabel": "Inning", "slots": ["P", "C", "SS"], "coachRoles": [{"id": "r1", "label": "Umpire"}]}',
   '[{"slots": {"P": {"player_id": "c0000000-0000-0000-0000-000000000001"}, "C": null, "SS": {"helper_name": "Sam"}, "H1": null},
      "coachRoles": {"r1": {"team_staff_id": "f9000000-0000-0000-0000-000000000001"}}},
     {"slots": {"P": null}, "coachRoles": {}}]');

insert into public.benchmarks (id, owner_user_id, sport, title, subject_mode) values
  ('fb000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'Baseball', '60-yard dash', 'individual');
insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes, benchmark_id) values
  ('f6000000-0000-0000-0000-000000000002', 'e0000000-0000-0000-0000-000000000001', 1, 'benchmark', 'Dash', 10,
   'fb000000-0000-0000-0000-000000000001');

insert into public.practice_live_sessions (id, practice_id, controller_user_id, setup_present_player_ids)
values ('f8000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        array['c0000000-0000-0000-0000-000000000001']::uuid[]);

set local role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', true);
select is(public.live_session_start('f8000000-0000-0000-0000-000000000001', null, gen_random_uuid()) ->> 'status', 'ok', 'started');

select is(public.live_session_detail('f8000000-0000-0000-0000-000000000001') -> 'scrimmage' ->> 'source', 'plan',
          'no session board yet: the plan''s board');
select is(public.live_session_detail('f8000000-0000-0000-0000-000000000001') #>> '{scrimmage,rounds,0,slots,P}', '#7 Player',
          'a player cell reads as jersey and first name');
select is(public.live_session_detail('f8000000-0000-0000-0000-000000000001') #>> '{scrimmage,rounds,0,slots,SS}', 'Sam',
          'a helper cell reads as the helper''s name');
select is(public.live_session_detail('f8000000-0000-0000-0000-000000000001') #> '{scrimmage,rounds,0,slots,C}', 'null'::jsonb,
          'an open slot is null');
select is(public.live_session_detail('f8000000-0000-0000-0000-000000000001') #>> '{scrimmage,rounds,0,coach_roles,r1}', 'Pat Coach',
          'a coach role reads as the coach''s name');
select is(public.live_session_detail('f8000000-0000-0000-0000-000000000001') #>> '{scrimmage,config,roundLabel}', 'Inning',
          'the config comes along');

insert into public.session_scrimmage_boards (live_session_id, practice_activity_id, rounds, created_by)
values ('f8000000-0000-0000-0000-000000000001', 'f6000000-0000-0000-0000-000000000001',
        '[{"slots": {"P": {"helper_name": "Dad"}}}]', 'a0000000-0000-0000-0000-000000000001');
select is(public.live_session_detail('f8000000-0000-0000-0000-000000000001') #>> '{scrimmage,rounds,0,slots,P}', 'Dad',
          'a session board wins over the plan');

select is(public.live_session_command('f8000000-0000-0000-0000-000000000001', null, gen_random_uuid(), 'jump_to',
          '{"activity_id": "f6000000-0000-0000-0000-000000000002"}') ->> 'status', 'ok', 'jump to the benchmark');
select is(public.live_session_detail('f8000000-0000-0000-0000-000000000001') -> 'benchmarks',
          '[{"target_id": "f6000000-0000-0000-0000-000000000002", "station_id": null,
             "benchmark_id": "fb000000-0000-0000-0000-000000000001", "version_id": null,
             "occurrence_key": "pa:f6000000-0000-0000-0000-000000000002", "title": "60-yard dash"}]'::jsonb,
          'a benchmark activity, with the web''s occurrence key');
reset role;

select * from finish();
rollback;
