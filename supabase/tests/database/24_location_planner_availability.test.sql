-- 20261226000000: a location its owner marked available to planners is visible,
-- with its areas, to coaches who can build practices for that owner's team,
-- and to nobody else.
begin;
select plan(18);

insert into public.sublocations (id, location_id, name) values
  ('d1000000-0000-0000-0000-000000000001', 'd0000000-0000-0000-0000-000000000001', 'Court 1');
update public.practices set location_id = null where location_id = 'd0000000-0000-0000-0000-000000000001';

create function pg_temp.act_as(p_user int) returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000000' || p_user, true)
$$;
create function pg_temp.sees() returns int language sql as $$
  select (select count(*)::int from public.locations where id = 'd0000000-0000-0000-0000-000000000001')
    + 10 * (select count(*)::int from public.sublocations where location_id = 'd0000000-0000-0000-0000-000000000001')
$$;

set local role authenticated;
select pg_temp.act_as(3);
select is(pg_temp.sees(), 0, 'not shared: the planner sees neither the location nor its areas');

select pg_temp.act_as(1);
select lives_ok($$select public.set_location_team_availability('d0000000-0000-0000-0000-000000000001', true)$$, 'the owner shares it');
select is(pg_temp.sees(), 11, 'the owner still sees it');

select pg_temp.act_as(3);
select is(pg_temp.sees(), 11, 'shared: the planner sees the location and its area');
select lives_ok($$insert into public.practices (id, team_id, status, name, location_id) values
  ('e1000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000001', 'draft', 'Planned', 'd0000000-0000-0000-0000-000000000001')$$,
  'the planner can plan a practice there');
select lives_ok($$insert into public.practice_activities (practice_id, type, name, position, sublocation_id) values
  ('e1000000-0000-0000-0000-000000000001', 'activity', 'Shooting', 0, 'd1000000-0000-0000-0000-000000000001')$$,
  'and put an activity in its area');
reset role;
delete from public.practice_activities where practice_id = 'e1000000-0000-0000-0000-000000000001';
delete from public.practices where id = 'e1000000-0000-0000-0000-000000000001';

set local role authenticated;
select pg_temp.act_as(3);
select is(pg_temp.sees(), 11, 'with no practice there, sharing alone is enough');
update public.locations set name = 'Hijacked' where id = 'd0000000-0000-0000-0000-000000000001';
select is((select name from public.locations where id = 'd0000000-0000-0000-0000-000000000001'), 'Test Gym A', 'the planner cannot rename it');
select throws_ok($$insert into public.sublocations (location_id, name) values ('d0000000-0000-0000-0000-000000000001', 'Mine')$$,
  '42501', null, 'or add areas to it');
select throws_ok($$select public.set_location_team_availability('d0000000-0000-0000-0000-000000000001', false)$$,
  'P0001', null, 'or change who it is shared with');
select is((select count(*)::int from public.locations where id = 'd0000000-0000-0000-0000-000000000002'), 0, 'another coach''s location stays hidden');

select pg_temp.act_as(4);
select is(pg_temp.sees(), 0, 'an assistant who cannot plan does not see it');
select pg_temp.act_as(2);
select is(pg_temp.sees(), 0, 'nor does a coach on another team');

-- The policy still lets a new row come straight back (20260821000000).
select lives_ok($$insert into public.locations (owner_user_id, name) values ('a0000000-0000-0000-0000-000000000002', 'New Gym') returning id$$,
  'creating a location with RETURNING still works');

-- Losing the planner role, leaving the team, or unsharing all end it.
reset role;
update public.team_staff set can_build_practices = false where id = 'f0000000-0000-0000-0000-000000000003';
set local role authenticated;
select pg_temp.act_as(3);
select is(pg_temp.sees(), 0, 'planning permission removed: hidden again');
reset role;
update public.team_staff set can_build_practices = true, archived_at = now() where id = 'f0000000-0000-0000-0000-000000000003';
set local role authenticated;
select is(pg_temp.sees(), 0, 'off the team: hidden');
reset role;
update public.team_staff set archived_at = null where id = 'f0000000-0000-0000-0000-000000000003';
update public.locations set available_to_team_planners = false where id = 'd0000000-0000-0000-0000-000000000001';
set local role authenticated;
select is(pg_temp.sees(), 0, 'unshared: hidden');

reset role;
set local role anon;
select throws_ok($$select public.plans_for_team_of('a0000000-0000-0000-0000-000000000001')$$, '42501', null, 'signed out: cannot call the helper');

select * from finish();
rollback;
