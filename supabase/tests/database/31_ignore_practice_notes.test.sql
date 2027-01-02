-- 20270102000100: Ignore on Home's unreviewed note prompt.
begin;
select plan(7);
create function pg_temp.act_as(p int) returns void language sql as $$ select set_config('request.jwt.claim.sub', ('a0000000-0000-0000-0000-00000000000' || p), true) $$;
create function pg_temp.waiting() returns int language sql as $$ select cardinality(public.get_teams_with_unviewed_notes(array['b0000000-0000-0000-0000-000000000001']::uuid[])) $$;
update public.notes set viewed_at = now() where viewed_at is null;
insert into public.practice_live_sessions (practice_id, status, ended_at)
  values ('e0000000-0000-0000-0000-000000000001', 'completed', now());
insert into public.notes (practice_id, created_by, text) values ('e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'one');

set local role authenticated;
select pg_temp.act_as(1);
select is(pg_temp.waiting(), 1, 'an unreviewed note prompts');
select pg_temp.act_as(2);
select throws_ok($$select public.ignore_team_practice_notes('b0000000-0000-0000-0000-000000000001')$$, '42501', null, 'another team''s coach cannot ignore it');
select pg_temp.act_as(1);
select is(pg_temp.waiting(), 1, 'so it still prompts');
select lives_ok($$select public.ignore_team_practice_notes('b0000000-0000-0000-0000-000000000001')$$, 'the head coach ignores it');
select is(pg_temp.waiting(), 0, 'and it stops prompting');
select is((select count(*) from public.notes where text = 'one' and archived_at is null), 1::bigint, 'the note is kept');
reset role;
insert into public.notes (practice_id, created_by, text) values ('e0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'two');
set local role authenticated;
select is(pg_temp.waiting(), 1, 'a later note prompts again');
select * from finish();
rollback;
