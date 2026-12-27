-- 20261227000000: deleting an account hands shared teams over or deletes
-- them, removes everything personal, and leaves other coaches' work whole.
begin;
select plan(38);

create function pg_temp.u(p int) returns uuid language sql immutable as $$ select ('a0000000-0000-0000-0000-00000000000' || p)::uuid $$;
create function pg_temp.act_as(p int) returns void language sql as $$ select set_config('request.jwt.claim.sub', pg_temp.u(p)::text, true) $$;

-- Coach A (1) owns Team A with assistants 3 and 4, a solo team, and an
-- archived one. Coach A is also an assistant on Coach B's team.
insert into public.teams (id, owner_user_id, name, sport, timezone) values
  ('b1000000-0000-0000-0000-000000000001', pg_temp.u(1), 'Solo Team', 'Basketball', 'America/Phoenix'),
  ('b1000000-0000-0000-0000-000000000002', pg_temp.u(1), 'Old Team', 'Basketball', 'America/Phoenix');
update public.teams set archived_at = now() where id = 'b1000000-0000-0000-0000-000000000002';
insert into public.team_staff (team_id, user_id, first_name, last_name, role) values
  ('b0000000-0000-0000-0000-000000000002', pg_temp.u(1), 'Coach', 'A', 'assistant_coach');

-- Coach A's own things.
insert into public.sublocations (id, location_id, name) values
  ('d1000000-0000-0000-0000-000000000001', 'd0000000-0000-0000-0000-000000000001', 'Court 1');
insert into public.assets (id, owner_user_id, name, type, sport) values
  ('ca000000-0000-0000-0000-000000000001', pg_temp.u(1), 'Cones', 'team_equipment', 'General'),
  ('ca000000-0000-0000-0000-000000000002', pg_temp.u(1), 'Unused Hoops', 'team_equipment', 'General');
insert into public.skill_tags (id, category_id, scope, owner_user_id, name)
  select '5a000000-0000-0000-0000-000000000001', id, 'coach', pg_temp.u(1), 'ZZ Own Tag' from public.skill_categories limit 1;
insert into public.activity_library (id, owner_user_id, name, sport) values
  ('1a000000-0000-0000-0000-000000000001', pg_temp.u(1), 'Zigzag', 'Basketball');
insert into public.drill_tags (activity_library_id, skill_tag_id) values
  ('1a000000-0000-0000-0000-000000000001', '5a000000-0000-0000-0000-000000000001');
insert into public.templates (id, owner_user_id, sport, name) values
  ('7a000000-0000-0000-0000-000000000001', pg_temp.u(1), 'Basketball', 'Template');
insert into public.template_activities (id, template_id, position, type, name) values
  ('7b000000-0000-0000-0000-000000000001', '7a000000-0000-0000-0000-000000000001', 0, 'activity', 'Zigzag');
insert into public.player_focus_areas (player_id, skill_tag_id, created_by, note)
  values ('c0000000-0000-0000-0000-000000000001', '5a000000-0000-0000-0000-000000000001', pg_temp.u(1), 'Eyes up');

-- The same run practice on Team A, Coach B's team and the solo team, all
-- using Coach A's things.
create function pg_temp.practice(n int, p_team uuid, p_player uuid) returns void language plpgsql as $$
declare
  p uuid := ('e100000' || n || '-0000-0000-0000-000000000001')::uuid;
  a uuid := ('e200000' || n || '-0000-0000-0000-000000000001')::uuid;
  l uuid := ('e300000' || n || '-0000-0000-0000-000000000001')::uuid;
  k uuid := ('e400000' || n || '-0000-0000-0000-000000000001')::uuid;
  g uuid := ('e500000' || n || '-0000-0000-0000-000000000001')::uuid;
begin
  insert into public.practices (id, team_id, status, name, template_id, location_id, sublocation_id, created_by) values
    (p, p_team, 'scheduled', 'Run', '7a000000-0000-0000-0000-000000000001', 'd0000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', pg_temp.u(1));
  insert into public.practice_activities (id, practice_id, position, type, name, library_activity_id, template_activity_id, sublocation_id) values
    (a, p, 0, 'activity', 'Zigzag', '1a000000-0000-0000-0000-000000000001', '7b000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001');
  insert into public.practice_activity_equipment (practice_activity_id, asset_id) values (a, 'ca000000-0000-0000-0000-000000000001');
  insert into public.practice_live_sessions (id, practice_id, status, controller_user_id, current_practice_activity_id) values (l, p, 'active', pg_temp.u(1), a);
  insert into public.session_access_tokens (id, live_session_id, scope, created_by, expires_at) values (k, l, 'helper_attendance', pg_temp.u(1), now() + interval '1 day');
  insert into public.session_attendance (session_id, player_id, status, marked_via_token_id) values (l, p_player, 'present', k);
  insert into public.session_groups (id, session_id, practice_activity_id, group_number, created_by) values (g, l, a, 1, pg_temp.u(1));
  insert into public.session_group_members (group_id, player_id) values (g, p_player);
  insert into public.session_scrimmage_boards (live_session_id, practice_activity_id, rounds, created_by) values (l, a, '[]', pg_temp.u(1));
  insert into public.planned_absences (practice_id, player_id, noted_by) values (p, p_player, pg_temp.u(1));
  insert into public.user_events (event_via_token_id, event_type) values (k, 'helper_opened');
end $$;
insert into public.players (id, team_id, first_name, last_name) values
  ('c1000000-0000-0000-0000-000000000001', 'b1000000-0000-0000-0000-000000000001', 'Solo', 'Player');
select pg_temp.practice(1, 'b0000000-0000-0000-0000-000000000001', 'c0000000-0000-0000-0000-000000000001');
select pg_temp.practice(2, 'b0000000-0000-0000-0000-000000000002', 'c0000000-0000-0000-0000-000000000002');
select pg_temp.practice(3, 'b1000000-0000-0000-0000-000000000001', 'c1000000-0000-0000-0000-000000000001');

-- Two benchmarks: one Coach B's team records against, one only the solo team does.
create function pg_temp.bench(n int, p_team uuid, p_title text) returns void language plpgsql as $$
declare
  b uuid := ('be00000' || n || '-0000-0000-0000-000000000001')::uuid;
  v uuid := ('bf00000' || n || '-0000-0000-0000-000000000001')::uuid;
  tb uuid;
begin
  insert into public.benchmarks (id, owner_user_id, sport, title, subject_mode, created_by) values (b, pg_temp.u(1), 'Basketball', p_title, 'individual', pg_temp.u(1));
  insert into public.benchmark_versions (id, benchmark_id, version_number, metric_type, direction, result_rule, scored_attempts, instructions, title_snapshot, created_by)
    values (v, b, 1, 'time', 'lower', 'best', 2, '', p_title, pg_temp.u(1));
  insert into public.team_benchmarks (team_id, benchmark_id, adopted_version_id, created_by) values (p_team, b, v, pg_temp.u(1)) returning id into tb;
  insert into public.benchmark_target_revisions (team_benchmark_id, protocol_version_id, threshold_value, created_by) values (tb, v, 5, pg_temp.u(1));
  insert into public.benchmark_assessments (team_id, benchmark_id, protocol_version_id, measured_at, measured_local_date, timezone, created_by)
    values (p_team, b, v, now(), current_date, 'America/Phoenix', pg_temp.u(1));
end $$;
select pg_temp.bench(1, 'b0000000-0000-0000-0000-000000000002', 'ZZ Shared Sprint');
select pg_temp.bench(2, 'b1000000-0000-0000-0000-000000000001', 'ZZ Solo Sprint');

-- What the screen shows.
select pg_temp.act_as(1);
set local role authenticated;
select is(jsonb_array_length(public.get_account_deletion_summary() -> 'teams'), 2, 'the summary lists the teams you own, not archived ones');
select is(jsonb_path_query_first(public.get_account_deletion_summary(), '$.teams[*] ? (@.name == "Test Team A").coaches.size()')::int, 2, 'with the coaches who could take a shared team');
select is(jsonb_path_query_first(public.get_account_deletion_summary(), '$.teams[*] ? (@.name == "Solo Team").coaches.size()')::int, 0, 'and none for a team of your own');
select throws_ok($$select public.delete_account('a0000000-0000-0000-0000-000000000001', '{}')$$, '42501', null, 'a coach cannot call the deletion directly');
select throws_ok($$select public.check_account_deletion('a0000000-0000-0000-0000-000000000002', '{}')$$, '42501', null, 'or look into another account');
reset role;
select set_config('request.jwt.claim.sub', '', true);

-- Choices.
select throws_ok($$select public.delete_account('a0000000-0000-0000-0000-000000000001', '{}')$$, 'team_choice_missing', 'a shared team needs a choice');
select throws_ok($$select public.delete_account('a0000000-0000-0000-0000-000000000001', '{"b0000000-0000-0000-0000-000000000001":"a0000000-0000-0000-0000-000000000002"}')$$,
  'team_choice_invalid', 'a team cannot go to a coach who is not on it');
update public.profiles set deactivated_at = now() where id = pg_temp.u(4);
select throws_ok($$select public.delete_account('a0000000-0000-0000-0000-000000000001', '{"b0000000-0000-0000-0000-000000000001":"a0000000-0000-0000-0000-000000000004"}')$$,
  'team_choice_invalid', 'or to a deactivated account');
select ok(exists (select 1 from auth.users where id = pg_temp.u(1)), 'a refused deletion changes nothing');

-- Hand Team A to the assistant (3).
select lives_ok($$select public.delete_account('a0000000-0000-0000-0000-000000000001', '{"b0000000-0000-0000-0000-000000000001":"a0000000-0000-0000-0000-000000000003"}')$$, 'the account is deleted');
select ok(not exists (select 1 from auth.users where id = pg_temp.u(1)), 'the sign-in is gone');
select ok(not exists (select 1 from public.profiles where id = pg_temp.u(1)), 'the profile is gone');
select is((select owner_user_id from public.teams where id = 'b0000000-0000-0000-0000-000000000001'), pg_temp.u(3), 'Team A has its new owner');
select is((select role from public.team_staff where team_id = 'b0000000-0000-0000-0000-000000000001' and user_id = pg_temp.u(3)), 'head_coach', 'who is its head coach');
select ok(not exists (select 1 from public.teams where id in ('b1000000-0000-0000-0000-000000000001', 'b1000000-0000-0000-0000-000000000002')), 'the solo and archived teams are gone');
select ok(not exists (select 1 from public.players where id = 'c1000000-0000-0000-0000-000000000001'), 'with their players');
select ok(not exists (select 1 from public.practices where id = 'e1000003-0000-0000-0000-000000000001'), 'and practices');
select is((select count(*)::int from public.team_staff where user_id = pg_temp.u(1) or (first_name = 'Coach' and last_name = 'A')), 0, 'the coach is on no roster');

-- What stays is whole, for the new owner and for Coach B.
select is((select l.name || '/' || s.name from public.practices p join public.locations l on l.id = p.location_id join public.sublocations s on s.id = p.sublocation_id
  where p.id = 'e1000001-0000-0000-0000-000000000001' and l.owner_user_id = pg_temp.u(3)), 'Test Gym A/Court 1', 'Team A keeps its place, now the new owner''s');
select is((select l.name || '/' || s.name from public.practices p join public.locations l on l.id = p.location_id join public.sublocations s on s.id = p.sublocation_id
  where p.id = 'e1000002-0000-0000-0000-000000000001' and l.owner_user_id = pg_temp.u(2)), 'Test Gym A/Court 1', 'Coach B''s practice keeps its place too');
select is((select string_agg(a.name, ',') from public.practice_activity_equipment e join public.assets a on a.id = e.asset_id
  where e.practice_activity_id = 'e2000001-0000-0000-0000-000000000001' and a.owner_user_id = pg_temp.u(3)), 'Cones', 'Team A keeps its equipment');
select is((select string_agg(a.name, ',') from public.practice_activity_equipment e join public.assets a on a.id = e.asset_id
  where e.practice_activity_id = 'e2000002-0000-0000-0000-000000000001' and a.owner_user_id = pg_temp.u(2)), 'Cones', 'so does Coach B''s practice');
select is((select count(*)::int from public.assets where name = 'Unused Hoops'), 0, 'equipment nobody else used is gone');
select is((select t.name || '/' || t.owner_user_id from public.practice_activities pa join public.skill_tags t on t.id = pa.tag_snapshot[1]
  where pa.id = 'e2000001-0000-0000-0000-000000000001'), 'ZZ Own Tag/' || pg_temp.u(3), 'goals still know what the deleted drill trained');
select is((select count(*)::int from public.activity_library where id = '1a000000-0000-0000-0000-000000000001'), 0, 'the drill library is gone');
select is((select count(*)::int from public.practice_activities where id in ('e2000001-0000-0000-0000-000000000001', 'e2000002-0000-0000-0000-000000000001')), 2, 'the plans are not');
select is((select count(*)::int from public.session_attendance), 2, 'attendance stays');
select is((select count(*)::int from public.session_group_members), 2, 'groups stay');
select is((select count(*)::int from public.session_scrimmage_boards where created_by is null), 2, 'boards stay, without who made them');
select is((select count(*)::int from public.planned_absences where noted_by is null), 2, 'absences stay, without who noted them');
select is((select note from public.player_focus_areas where player_id = 'c0000000-0000-0000-0000-000000000001'), 'Eyes up', 'a player keeps their focus note');
select is((select count(*)::int from public.team_departures where departed_name = 'A coach who deleted their account'), 2, 'both head coaches are told');
select is((select count(*)::int from public.user_events where event_type = 'helper_opened'), 3, 'usage events stay');

select is((select owner_user_id from public.benchmarks where title = 'ZZ Shared Sprint'), pg_temp.u(2), 'a benchmark Coach B records against becomes theirs');
select is((select count(*)::int from public.benchmark_assessments where benchmark_id = 'be000001-0000-0000-0000-000000000001'), 1, 'with its results');
select is((select count(*)::int from public.benchmarks where title = 'ZZ Solo Sprint'), 0, 'one only the solo team used is gone');

-- Everyone else, choosing delete.
update public.profiles set deactivated_at = null where id = pg_temp.u(4);
select lives_ok($$select public.delete_account('a0000000-0000-0000-0000-000000000003', '{"b0000000-0000-0000-0000-000000000001":"delete"}')$$, 'the new owner can delete the team with their account');
select ok(not exists (select 1 from public.teams where id = 'b0000000-0000-0000-0000-000000000001'), 'and it is gone');

select * from finish();
rollback;
