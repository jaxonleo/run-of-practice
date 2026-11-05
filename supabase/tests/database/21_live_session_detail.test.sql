-- 20261107000100: live_session_detail (groups, who's here, focus notes for
-- the current drill) and live_session_start seeding a drill's groups.
begin;
select plan(11);

insert into public.players (id, team_id, first_name, last_name) values
  ('c0000000-0000-0000-0000-0000000000a2', 'b0000000-0000-0000-0000-000000000001', 'Player', 'A2'),
  ('c0000000-0000-0000-0000-0000000000a3', 'b0000000-0000-0000-0000-000000000001', 'Player', 'A3'),
  ('c0000000-0000-0000-0000-0000000000a4', 'b0000000-0000-0000-0000-000000000001', 'Player', 'A4');
-- A "Hitting" drill tagged with a Hitting skill; A1 has a hitting focus
-- note and a fielding one, A4 (absent today) a hitting one.
insert into public.skill_categories (id, name, sport) values
  ('f1000000-0000-0000-0000-000000000001', 'Hitting', 'Baseball'),
  ('f1000000-0000-0000-0000-000000000002', 'Fielding', 'Baseball');
insert into public.skill_tags (id, category_id, name, scope) values
  ('f2000000-0000-0000-0000-000000000001', 'f1000000-0000-0000-0000-000000000001', 'Swing path', 'global');
insert into public.activity_library (id, name, sport, owner_user_id) values ('f3000000-0000-0000-0000-000000000001', 'Tee work', 'Baseball', 'a0000000-0000-0000-0000-000000000001');
insert into public.drill_tags (activity_library_id, skill_tag_id) values
  ('f3000000-0000-0000-0000-000000000001', 'f2000000-0000-0000-0000-000000000001');
insert into public.player_focus_areas (player_id, category_id, note) values
  ('c0000000-0000-0000-0000-000000000001', 'f1000000-0000-0000-0000-000000000001', 'Stay through the ball'),
  ('c0000000-0000-0000-0000-000000000001', 'f1000000-0000-0000-0000-000000000002', 'Glove down'),
  ('c0000000-0000-0000-0000-0000000000a4', 'f1000000-0000-0000-0000-000000000001', 'Hands inside');

insert into public.practice_activities (id, practice_id, position, type, name, duration_minutes, grouping, library_activity_id) values
  ('f6000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 0, 'activity', 'Tee work', 10, 'partners',
   'f3000000-0000-0000-0000-000000000001');
insert into public.practice_live_sessions (id, practice_id, controller_user_id, setup_present_player_ids)
values ('f8000000-0000-0000-0000-000000000001', 'e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001',
        array['c0000000-0000-0000-0000-000000000001', 'c0000000-0000-0000-0000-0000000000a2', 'c0000000-0000-0000-0000-0000000000a3']::uuid[]);

set local role authenticated;
select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000001', true);
select is(public.live_session_start('f8000000-0000-0000-0000-000000000001', null, gen_random_uuid()) ->> 'status', 'ok', 'started');
create temporary table d as select public.live_session_detail('f8000000-0000-0000-0000-000000000001') as j;

select is((select j ->> 'activity_id' from d), 'f6000000-0000-0000-0000-000000000001', 'detail is for the current activity');
select is((select jsonb_array_length(j -> 'present_ids') from d), 3, 'three players are here');
select is((select jsonb_array_length(j -> 'groups') from d), 2, 'three present players make two partner groups');
select is((select sum(jsonb_array_length(g -> 'player_ids'))::int from d, jsonb_array_elements(j -> 'groups') g), 3,
          'every present player is in a group');
select is((select j -> 'focus' -> 'f6000000-0000-0000-0000-000000000001' ->> 'c0000000-0000-0000-0000-000000000001' from d),
          'Stay through the ball', 'a present player''s focus note for this drill''s skill');
select is((select j -> 'focus' -> 'f6000000-0000-0000-0000-000000000001' ? 'c0000000-0000-0000-0000-0000000000a4' from d), false,
          'an absent player''s note is left out');
select is((select j -> 'statuses' ->> 'c0000000-0000-0000-0000-0000000000a4' from d), 'absent',
          'each player''s latest attendance status');
select is((select count(*)::int from d, jsonb_each(j -> 'focus' -> 'f6000000-0000-0000-0000-000000000001')), 1,
          'notes for other skills are left out');

select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-000000000002', true);
select throws_ok($$ select public.live_session_detail('f8000000-0000-0000-0000-000000000001') $$,
                 '42501', 'live session not found', 'a coach on another team cannot read it');
reset role;
set local role anon;
select throws_ok($$ select public.live_session_detail('f8000000-0000-0000-0000-000000000001') $$,
                 '42501', null, 'nor can the anon key');
reset role;

select * from finish();
rollback;
