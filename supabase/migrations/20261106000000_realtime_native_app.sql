-- iOS app, phase 1: live sync. The native app subscribes to Realtime
-- postgres_changes (RLS applies per subscriber, so each coach only hears
-- about rows they can already read) and refreshes when something it shows
-- changes: a practice scheduled/edited, a plan changed, the roster or staff
-- changed, a team renamed. practice_live_sessions and profiles were already
-- published (20260707000100). The website doesn't subscribe to these.
do $$
declare t text;
begin
  foreach t in array array['practices', 'practice_activities', 'players', 'team_staff', 'teams'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;
