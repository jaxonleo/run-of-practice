-- Home's "a practice note hasn't been reviewed yet" prompt could only be
-- cleared by opening each practice in History. Ignore clears it for the
-- team in one tap: every note the prompt counts (the same criteria as
-- get_teams_with_unviewed_notes) is marked viewed. Nothing is deleted, and a
-- note added later prompts again. SECURITY DEFINER because on Free the prompt
-- also counts notes older than the visible history, which RLS would not let
-- a direct update reach.
create function public.ignore_team_practice_notes(p_team_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.can_manage_team(p_team_id) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  update public.notes n
  set viewed_at = now()
  from public.practices p
  where n.practice_id = p.id
    and p.team_id = p_team_id
    and p.archived_at is null
    and n.archived_at is null
    and n.viewed_at is null
    and exists (select 1 from public.practice_live_sessions s
                where s.practice_id = p.id and s.status = 'completed');
end;
$$;

revoke all on function public.ignore_team_practice_notes(uuid) from public, anon;
grant execute on function public.ignore_team_practice_notes(uuid) to authenticated;
