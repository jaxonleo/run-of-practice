-- "Available to this team's planners" on a location had no visible effect:
-- can_use_location_for_team honors available_to_team_planners when a practice
-- is saved, but locations_select_access never did, so a delegated planner
-- could not see the location to pick it until one of the team's practices
-- already used it. Equipment had the same gap, closed for assets in
-- 20260901000200; this is the location half.
--
-- Narrower than the equipment rule: the viewer must be able to build
-- practices for a team the location's owner is on staff of, the same
-- condition can_use_location_for_team applies.
--
-- The helper takes the owner, not the location, so the locations policy never
-- looks itself up (see 20260821000000 for the RETURNING bug that causes).
create function public.plans_for_team_of(p_owner_user_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.team_staff ts
    where ts.user_id = p_owner_user_id
      and ts.archived_at is null
      and public.can_build_practice_for_team(ts.team_id)
  );
$$;
revoke execute on function public.plans_for_team_of(uuid) from public, anon;
grant execute on function public.plans_for_team_of(uuid) to authenticated, service_role;

-- The first two branches are unchanged from the live definition.
drop policy if exists "locations_select_access" on public.locations;
create policy "locations_select_access" on public.locations
  for select using (
    public.can_access_owned(organization_id, owner_user_id)
    or exists (
      select 1 from public.practices p
      where p.location_id = locations.id and public.can_access_team(p.team_id)
    )
    or (
      locations.available_to_team_planners
      and locations.owner_user_id is not null
      and public.plans_for_team_of(locations.owner_user_id)
    )
  );

-- Same new branch here: this gates reading a location's areas and putting one
-- on an activity or station.
create or replace function public.can_access_location(p_location_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.can_access_owned(l.organization_id, l.owner_user_id), false)
    or exists (
      select 1 from public.practices p
      where p.location_id = p_location_id and public.can_access_team(p.team_id)
    )
    or (
      l.available_to_team_planners
      and l.owner_user_id is not null
      and public.plans_for_team_of(l.owner_user_id)
    )
  from public.locations l where l.id = p_location_id;
$$;
