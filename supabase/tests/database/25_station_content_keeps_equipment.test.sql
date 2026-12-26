-- 20261226000100: planning a delegated station keeps the head coach's own
-- equipment on it, still lets the planner take it off, and still refuses to
-- add equipment that isn't shared with them.
begin;
select plan(8);

insert into public.assets (id, owner_user_id, name, type, sport, available_to_team_planners) values
  ('ca000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'Private Cones', 'team_equipment', 'General', false),
  ('ca000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000001', 'Private Hoops', 'team_equipment', 'General', false),
  ('ca000000-0000-0000-0000-000000000003', 'a0000000-0000-0000-0000-000000000001', 'Shared Balls', 'team_equipment', 'General', true);
insert into public.practices (id, team_id, status, name) values
  ('e1000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000001', 'draft', 'Stations');
insert into public.practice_activities (id, practice_id, type, name, position) values
  ('e2000000-0000-0000-0000-000000000001', 'e1000000-0000-0000-0000-000000000001', 'station_block', 'Block', 0);
insert into public.station_blocks (id, practice_activity_id) values
  ('e3000000-0000-0000-0000-000000000001', 'e2000000-0000-0000-0000-000000000001');
insert into public.stations (id, station_block_id, position, name, delegated_to) values
  ('e4000000-0000-0000-0000-000000000001', 'e3000000-0000-0000-0000-000000000001', 0, 'Station 1', 'f0000000-0000-0000-0000-000000000003');
insert into public.station_equipment (station_id, asset_id) values
  ('e4000000-0000-0000-0000-000000000001', 'ca000000-0000-0000-0000-000000000001');

create function pg_temp.act_as(p_user int) returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a0000000-0000-0000-0000-00000000000' || p_user, true)
$$;
create function pg_temp.save(p_assets uuid[]) returns jsonb language sql as $$
  select public.update_station_content('e1000000-0000-0000-0000-000000000001', 'e2000000-0000-0000-0000-000000000001',
    'e4000000-0000-0000-0000-000000000001', 'Zigzag', null, null, null, null, 'whole', null, p_assets)
$$;
create function pg_temp.has() returns text language sql as $$
  select coalesce(string_agg(right(asset_id::text, 1), ',' order by asset_id), '') from public.station_equipment
  where station_id = 'e4000000-0000-0000-0000-000000000001'
$$;

set local role authenticated;
select pg_temp.act_as(3);
select lives_ok($$select pg_temp.save(array['ca000000-0000-0000-0000-000000000001']::uuid[])$$, 'the planner saves the station');
select is((select name from public.stations where id = 'e4000000-0000-0000-0000-000000000001'), 'Zigzag', 'the save went through');
select is(pg_temp.has(), '1', 'the head coach''s unshared equipment is still there');

select pg_temp.save(array['ca000000-0000-0000-0000-000000000001', 'ca000000-0000-0000-0000-000000000002', 'ca000000-0000-0000-0000-000000000003', null]::uuid[]);
select is(pg_temp.has(), '1,3', 'shared equipment is added; other unshared equipment is not');

select pg_temp.save(array['ca000000-0000-0000-0000-000000000003']::uuid[]);
select is(pg_temp.has(), '3', 'the planner can take the unshared one off');
select pg_temp.save(array['ca000000-0000-0000-0000-000000000001', 'ca000000-0000-0000-0000-000000000003']::uuid[]);
select is(pg_temp.has(), '3', 'and cannot add it back');

select pg_temp.save(null);
select is(pg_temp.has(), '', 'no list clears the equipment');

select pg_temp.act_as(4);
select throws_ok($$select pg_temp.save(null)$$, '42501', null, 'a coach who was not asked cannot save it');

select * from finish();
rollback;
