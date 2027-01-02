-- 20270102000000: arriving late and leaving early.
begin;
select plan(13);
create function pg_temp.act_as(p int) returns void language sql as $$ select set_config('request.jwt.claim.sub', ('a0000000-0000-0000-0000-00000000000' || p), true) $$;
create function pg_temp.put(s text) returns void language sql as $$
  select public.set_planned_attendance(jsonb_build_array(jsonb_build_object('practice_id', 'e0000000-0000-0000-0000-000000000001', 'player_id', 'c0000000-0000-0000-0000-000000000001', 'status', s))) $$;
insert into public.players (id, team_id, first_name, last_name) values ('c9000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-000000000002', 'Other', 'Team');

set local role authenticated;
select pg_temp.act_as(1);
select lives_ok($$select pg_temp.put('late')$$, 'a coach marks a player late');
select is((select kind from public.planned_partial_attendance), 'late', 'and it is kept');
select is((select count(*) from public.planned_absences where player_id = 'c0000000-0000-0000-0000-000000000001'), 0::bigint, 'which is not an absence');
select pg_temp.put('early');
select is((select string_agg(kind, ',') from public.planned_partial_attendance), 'early', 'a change replaces it');
select pg_temp.put('out');
select is((select count(*) from public.planned_partial_attendance), 0::bigint, 'out clears early');
select is((select count(*) from public.planned_absences where player_id = 'c0000000-0000-0000-0000-000000000001'), 1::bigint, 'and is an absence');
select pg_temp.put('late');
select is((select count(*) from public.planned_absences where player_id = 'c0000000-0000-0000-0000-000000000001'), 0::bigint, 'late clears out');
select throws_ok($$select pg_temp.put('maybe')$$, 'P0001', null, 'nothing else is accepted');
select throws_ok($$insert into public.planned_partial_attendance (practice_id, player_id, kind, noted_by) values ('e0000000-0000-0000-0000-000000000001', 'c9000000-0000-0000-0000-000000000002', 'late', 'a0000000-0000-0000-0000-000000000001')$$, '42501', null, 'not a player from another team');
select ok(not ((public.start_or_join_live_session('e0000000-0000-0000-0000-000000000001')->'session'->'setup_present_player_ids') ? 'c0000000-0000-0000-0000-000000000001'), 'a late player starts unmarked');
select pg_temp.act_as(2);
select is((select count(*) from public.planned_partial_attendance), 0::bigint, 'another team''s coach sees nothing');
select throws_ok($$select pg_temp.put('coming')$$, '42501', null, 'and can change nothing');
select pg_temp.act_as(1);
select pg_temp.put('coming');
select is((select count(*) from public.planned_partial_attendance), 0::bigint, 'coming clears it');
select * from finish();
rollback;
