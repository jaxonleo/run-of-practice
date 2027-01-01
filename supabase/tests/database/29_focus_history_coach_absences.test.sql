-- 20261230000000: focus notes keep their history, and coaches can be marked out.
begin;
select plan(17);
create function pg_temp.act_as(p int) returns void language sql as $$ select set_config('request.jwt.claim.sub', ('a0000000-0000-0000-0000-00000000000' || p), true) $$;

insert into public.skill_categories (id, sport, name) values ('5c000000-0000-0000-0000-000000000001', 'Basketball', 'ZZ History');
insert into public.team_staff (id, team_id, user_id, first_name, last_name, role) values
  ('5f000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000002', 'Other', 'Team', 'assistant_coach');

set local role authenticated;
select pg_temp.act_as(1);
insert into public.player_focus_areas (player_id, category_id, note, created_by)
values ('c0000000-0000-0000-0000-000000000001', '5c000000-0000-0000-0000-000000000001', ' Stay low ', 'a0000000-0000-0000-0000-000000000001');
create temp view h as select note, changed_by from public.player_focus_history where category_id = '5c000000-0000-0000-0000-000000000001';
select is((select count(*) from h), 1::bigint, 'a new note is the first entry');
select is((select note from h), 'Stay low', 'as it was typed, trimmed');
select is((select changed_by from h), 'a0000000-0000-0000-0000-000000000001'::uuid, 'with who wrote it');
update public.player_focus_areas set note = 'Eyes up' where category_id = '5c000000-0000-0000-0000-000000000001';
select is((select count(*) from h), 2::bigint, 'a change adds an entry');
update public.player_focus_areas set note = 'Eyes up' where category_id = '5c000000-0000-0000-0000-000000000001';
select is((select count(*) from h), 2::bigint, 'saving the same words does not');
delete from public.player_focus_areas where category_id = '5c000000-0000-0000-0000-000000000001';
select is((select count(*) from h where note is null), 1::bigint, 'clearing it is kept too');
select throws_ok($$insert into public.player_focus_history (player_id, category_id, note) values ('c0000000-0000-0000-0000-000000000001', '5c000000-0000-0000-0000-000000000001', 'x')$$, '42501', null, 'nobody writes to the log by hand');
select throws_ok($$delete from public.player_focus_history$$, '42501', null, 'or removes from it');
select pg_temp.act_as(2);
select is((select count(*) from h), 0::bigint, 'a coach on another team sees none of it');

-- Coaches out.
select pg_temp.act_as(1);
create temp view s as select id from public.team_staff where team_id = 'b0000000-0000-0000-0000-000000000001' and archived_at is null order by id limit 1;
select isnt((select id from s), null, 'the seed team has a coach');
select lives_ok($$insert into public.planned_staff_absences (practice_id, staff_id, noted_by) values ('e0000000-0000-0000-0000-000000000001', (select id from s), 'a0000000-0000-0000-0000-000000000001')$$, 'a coach is marked out');
select throws_ok($$insert into public.planned_staff_absences (practice_id, staff_id, noted_by) values ('e0000000-0000-0000-0000-000000000001', '5f000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000001')$$, '42501', null, 'but not one from another team');
select pg_temp.act_as(2);
select is((select count(*) from public.planned_staff_absences), 0::bigint, 'another team''s coach sees nothing');
select throws_ok($$insert into public.planned_staff_absences (practice_id, staff_id, noted_by) values ('e0000000-0000-0000-0000-000000000001', '5f000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000002')$$, '42501', null, 'and can mark nobody');
select pg_temp.act_as(1);
delete from public.planned_staff_absences;
select is((select count(*) from public.planned_staff_absences), 0::bigint, 'back in again');

-- Deleting the player takes the history without the trigger tripping on it.
reset role;
insert into public.players (id, team_id, first_name, last_name) values ('c9000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000001', 'Temp', 'Player');
insert into public.player_focus_areas (player_id, category_id, note) values ('c9000000-0000-0000-0000-000000000001', '5c000000-0000-0000-0000-000000000001', 'Hello');
select lives_ok($$delete from public.players where id = 'c9000000-0000-0000-0000-000000000001'$$, 'a player with focus notes can still be deleted');
select is((select count(*) from public.player_focus_history where player_id = 'c9000000-0000-0000-0000-000000000001'), 0::bigint, 'and the history goes too');
select * from finish();
rollback;
