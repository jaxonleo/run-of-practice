import { createClient } from '@supabase/supabase-js'
export const SUPABASE_URL = import.meta.env.VITE_SUPABASE_URL || 'https://bepoojcbizxhqadrytjq.supabase.co'
export const SUPABASE_ANON_KEY = import.meta.env.VITE_SUPABASE_ANON_KEY || 'sb_publishable_z0atQT9uv4_9OZSlGe_awg_d07YcC7v'
export const supabase = createClient(SUPABASE_URL, SUPABASE_ANON_KEY)

// ── Auth (email OTP code) ────────────────────────────────────────────────────
// Interim primary method -- magic links kept breaking for coaches using the
// homescreen-installed PWA (link opens in Safari, not the installed app, so
// the PKCE code_verifier from the requesting context is never found). A
// typed code has no cross-context requirement. No emailRedirectTo: the
// email template shows only the code, not a clickable link, so there's
// nothing for a coach to tap into the wrong context.
export async function sendEmailOtp(email) {
  return supabase.auth.signInWithOtp({ email, options: { shouldCreateUser: true } })
}
export async function verifyEmailOtp(email, token) {
  return supabase.auth.verifyOtp({ email, token, type: 'email' })
}
export async function getCurrentSession() {
  const { data } = await supabase.auth.getSession()
  return data.session
}
export function onAuthStateChange(cb) {
  const { data } = supabase.auth.onAuthStateChange((event, session) => cb(session, event))
  return data.subscription
}
export async function signOut() {
  return supabase.auth.signOut()
}
// Name collection: profiles.first_name/last_name exist in the schema but are
// never populated by the auth trigger, so every coach greeting fell back to
// their raw email. Fetched once per session and cached in App state; caller
// treats a null first_name as "needs the one-time name prompt."
export async function fetchOwnProfile(userId) {
  const { data, error } = await supabase.from('profiles').select('first_name,last_name,email').eq('id', userId).maybeSingle()
  if (error) console.error('fetchOwnProfile:', error)
  return data
}
export async function updateOwnProfile(userId, { firstName, lastName }) {
  const { error } = await supabase.from('profiles').update({ first_name: firstName, last_name: lastName || null }).eq('id', userId)
  if (error) console.error('updateOwnProfile:', error)
  return { error }
}
// Private-drill disclosure dismissal (Delegated Planning spec, Section 3) --
// user-level, not per-drill, and stored on profiles rather than localStorage
// so it follows the coach across devices, unlike this app's existing
// localStorage-only dismissal conventions (Development Pulse's collapse
// state, etc.), which are fine for a per-device UI preference but not for a
// disclosure a coach may reasonably expect to have already dismissed once.
export async function fetchPrivateDrillWarningDismissed(userId) {
  const { data, error } = await supabase.from('profiles').select('dismissed_private_drill_warning').eq('id', userId).maybeSingle()
  if (error) { console.error('fetchPrivateDrillWarningDismissed:', error); return false }
  return !!(data && data.dismissed_private_drill_warning)
}
export async function setPrivateDrillWarningDismissed(userId, dismissed) {
  const { error } = await supabase.from('profiles').update({ dismissed_private_drill_warning: dismissed }).eq('id', userId)
  if (error) console.error('setPrivateDrillWarningDismissed:', error)
  return { error }
}

// Soft, reversible account close -- data stays intact, coach just vanishes
// from teammates' rosters until they sign back in.
export async function deactivateOwnAccount(userId) {
  const { error } = await supabase.from('profiles').update({ deactivated_at: new Date().toISOString() }).eq('id', userId)
  if (error) console.error('deactivateOwnAccount:', error)
  return { error }
}
// Checked right after a successful sign-in. Used to silently clear
// deactivated_at with no user-facing step at all -- real-usage feedback
// was that this was surprising ("did I actually mean to come back?"), so
// the caller now prompts (reactivate, or exit back out) before calling
// reactivateAccount below, rather than this function deciding for them.
export async function checkDeactivated(userId) {
  const { data } = await supabase.from('profiles').select('deactivated_at').eq('id', userId).maybeSingle()
  return !!(data && data.deactivated_at)
}
export async function reactivateAccount(userId) {
  const { error } = await supabase.from('profiles').update({ deactivated_at: null }).eq('id', userId)
  if (error) console.error('reactivateAccount:', error)
  return { error }
}


// ── Teams / roster ──────────────────────────────────────────────────────────────
// The rostered 'helper' role was retired and merged into assistant_coach
// (packaging handoff, 2026-10-14). "Helper" now means only a parent on an
// anonymous link (HelperView, /live/:token), never a roster role.
const ROLE_LABELS = { head_coach: 'Head Coach', assistant_coach: 'Assistant Coach' }
const ROLE_VALUES = { 'Head Coach': 'head_coach', 'Assistant Coach': 'assistant_coach' }

function mapPlayerRow(p) {
  return { id: p.id, firstName: p.first_name, lastName: p.last_name, jersey: p.jersey_number || '', positions: p.positions || [], bats: p.bats || '', throws: p.throws || '', notes: p.notes || '' }
}
function mapStaffRow(s) {
  return {
    id: s.id, name: (s.first_name + ' ' + s.last_name).trim(), role: ROLE_LABELS[s.role] || s.role, inviteEmail: s.invite_email, userId: s.user_id, addedBy: s.added_by, welcomedAt: s.welcomed_at, showOnHome: s.show_on_home !== false,
    headCoachSharesLibrary: s.head_coach_shares_library !== false, assistantSharesLibrary: s.assistant_shares_library !== false, canBuildPractices: !!s.can_build_practices,
  }
}
function splitName(name) {
  const parts = (name || '').trim().split(/\s+/)
  return { firstName: parts[0] || name || '', lastName: parts.slice(1).join(' ') }
}

export async function fetchMyTeams() {
  const [teamsRes, playersRes, staffRes, teamLocationsRes] = await Promise.all([
    // organizations(name, color) embed lets a team card show which org it
    // belongs to -- needs organizations_select_member's RLS to also grant
    // "anyone who can access a team owned by this org" (not just org_staff
    // members), or this embed silently comes back null for non-director
    // staff on an org team.
    // Oldest first. With no order, Postgres can hand rows back in a different
    // order after any change, and the first team is the Builder's default.
    supabase.from('teams').select('*, organizations(name, color)').is('archived_at', null).order('created_at').order('id'),
    supabase.from('players').select('*').is('archived_at', null),
    supabase.from('team_staff').select('*').is('archived_at', null),
    supabase.from('team_locations').select('*'),
  ])
  // Throw (don't return []) on a primary-query failure so a caller can tell
  // "genuinely no teams" from "the fetch failed" and keep its prior state
  // instead of blanking the UI on a transient auth/network blip.
  if (teamsRes.error) { console.error('fetchMyTeams:', teamsRes.error); throw teamsRes.error }
  const players = playersRes.data || []
  const staff = staffRes.data || []
  const teamIds = (teamsRes.data || []).map(t => t.id)
  const locationsByTeam = {}
  for (const tl of teamLocationsRes.data || []) (locationsByTeam[tl.team_id] ||= []).push(tl.location_id)
  // Pending/declined invites the caller sent (team_invites_select's RLS
  // shows a manager every invite for their own team, any status) -- the
  // Coaches tab shows these alongside real team_staff rows so a head coach
  // can see request status, not just who's already on the roster.
  const invitesRes = teamIds.length
    ? await supabase.from('team_invites').select('id, team_id, email, first_name, last_name, role, status, created_at').in('team_id', teamIds).in('status', ['pending', 'declined'])
    : { data: [] }
  const invitesByTeam = {}
  for (const i of invitesRes.data || []) (invitesByTeam[i.team_id] ||= []).push(mapTeamInviteRow(i))

  const [focusRes, deactivatedRes, planStatusRes] = await Promise.all([
    players.length ? supabase.from('player_focus_areas').select('id, player_id, category_id, note').in('player_id', players.map(p => p.id)) : Promise.resolve({ data: [] }),
    teamIds.length ? supabase.rpc('get_deactivated_staff_user_ids', { p_team_ids: teamIds }) : Promise.resolve({ data: [] }),
    teamIds.length ? supabase.rpc('get_teams_plan_status', { p_team_ids: teamIds }) : Promise.resolve({ data: [] }),
  ])
  // Packaging Phase E: per team, whether the owner's plan still covers it
  // (planActive, false = paused after a downgrade) and whether delegated
  // planning is allowed. Fails open: a missing row counts as active and
  // allowed, so a transport error never locks anyone out client-side (the
  // server is the real gate either way).
  if (planStatusRes.error) console.error('fetchMyTeams (plan status):', planStatusRes.error)
  const planStatusByTeam = {}
  for (const r of planStatusRes.data || []) planStatusByTeam[r.team_id] = r
  const focusByPlayer = {}
  for (const fa of focusRes.data || []) {
    if (!fa.category_id) continue
    ;(focusByPlayer[fa.player_id] ||= []).push({ id: fa.id, categoryId: fa.category_id, note: fa.note || '' })
  }
  const deactivatedUserIds = new Set(deactivatedRes.data || [])

  return (teamsRes.data || []).map(t => ({
    id: t.id,
    name: t.name,
    sport: t.sport,
    ownerUserId: t.owner_user_id,
    organizationId: t.organization_id,
    organizationName: t.organizations ? t.organizations.name : null,
    organizationColor: t.organizations ? t.organizations.color : null,
    timezone: t.timezone,
    startDate: t.start_date,
    endDate: t.end_date,
    colorPrimary: t.color_primary,
    colorSecondary: t.color_secondary,
    goalsWindowWeeks: t.goals_window_weeks || 4,
    goalsSavedAt: t.goals_saved_at,
    locationIds: locationsByTeam[t.id] || [],
    players: players.filter(p => p.team_id === t.id).map(p => Object.assign(mapPlayerRow(p), { focusAreas: focusByPlayer[p.id] || [] })),
    planActive: !planStatusByTeam[t.id] || planStatusByTeam[t.id].plan_active !== false,
    // canBuildPractices is the effective permission (granted AND the team's
    // plan includes delegated planning); canBuildPracticesGranted is the
    // stored grant, which a downgrade suspends but never clears.
    coaches: staff.filter(s => s.team_id === t.id && !(s.user_id && deactivatedUserIds.has(s.user_id))).map(mapStaffRow).map(c => {
      const allowed = !planStatusByTeam[t.id] || planStatusByTeam[t.id].delegation_allowed !== false
      return Object.assign(c, { canBuildPracticesGranted: c.canBuildPractices, canBuildPractices: c.canBuildPractices && allowed })
    }),
    invites: invitesByTeam[t.id] || [],
  }))
}

export async function createTeam(ownerUserId, { name, sport, colorPrimary, colorSecondary }) {
  const timezone = Intl.DateTimeFormat().resolvedOptions().timeZone
  const { error } = await supabase.from('teams').insert({ name, sport: sport || 'Basketball', owner_user_id: ownerUserId, timezone, color_primary: colorPrimary || null, color_secondary: colorSecondary || null })
  if (error) console.error('createTeam:', error)
  return { error }
}
export async function updateTeam(id, { name, sport, colorPrimary, colorSecondary }) {
  const row = { name, sport: sport || 'Basketball' }
  if (colorPrimary !== undefined) row.color_primary = colorPrimary || null
  if (colorSecondary !== undefined) row.color_secondary = colorSecondary || null
  const { error } = await supabase.from('teams').update(row).eq('id', id)
  if (error) console.error('updateTeam:', error)
  return { error }
}
// Full replace, same convention as setAssetLocations -- empty locationIds
// means no restriction has been set up (every location shows), matched by
// simply having no rows.
export async function setTeamLocations(teamId, locationIds) {
  await supabase.from('team_locations').delete().eq('team_id', teamId)
  const ids = (locationIds || []).filter(Boolean)
  if (ids.length) {
    const { error } = await supabase.from('team_locations').insert(ids.map(location_id => ({ team_id: teamId, location_id })))
    if (error) console.error('setTeamLocations:', error)
  }
}
export async function archiveTeam(id) {
  const { error } = await supabase.from('teams').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveTeam:', error)
  return { error }
}

export async function createPlayer(teamId, { firstName, lastName, jersey, positions, bats, throws, notes }) {
  const { error } = await supabase.from('players').insert({ team_id: teamId, first_name: firstName, last_name: lastName || '', jersey_number: jersey || null, positions: positions || [], bats: bats || null, throws: throws || null, notes: notes || null })
  if (error) console.error('createPlayer:', error)
  return { error }
}
// A pasted roster: one insert, so either every player is added or none.
export async function createPlayers(teamId, players) {
  const { error } = await supabase.from('players').insert(players.map(p => ({ team_id: teamId, first_name: p.firstName, last_name: p.lastName || '', jersey_number: p.jersey || null, positions: p.positions || [] })))
  if (error) console.error('createPlayers:', error)
  return { error }
}
export async function updatePlayer(id, { firstName, lastName, jersey, positions, bats, throws, notes }) {
  const { error } = await supabase.from('players').update({ first_name: firstName, last_name: lastName || '', jersey_number: jersey || null, positions: positions || [], bats: bats || null, throws: throws || null, notes: notes || null }).eq('id', id)
  if (error) console.error('updatePlayer:', error)
  return { error }
}
export async function archivePlayer(id) {
  const { error } = await supabase.from('players').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archivePlayer:', error)
  return { error }
}
// Structured focus areas -- a player <-> skill_tags join, replacing the old
// freeform text[]. skillTagId is either an existing tag (global/org/coach)
// or one just created via createSkillTag for a coach's own detail under a
// category.
export async function removePlayerFocusArea(id) {
  const { error } = await supabase.from('player_focus_areas').delete().eq('id', id)
  if (error) console.error('removePlayerFocusArea:', error)
  return { error }
}
// One row per (player, skill category) holds that category's freeform
// note -- Shooting gets one note, not a separate one under each of
// Form/Mechanics, Catch-and-Shoot, Off the Dribble and Free Throws.
// Called on every edit rather than a separate add-then-edit step;
// clearing the text back to empty deletes the row instead of leaving a
// blank one behind.
export async function setPlayerCategoryNote(playerId, categoryId, note, createdBy, existingId) {
  const trimmed = (note || '').trim()
  if (!trimmed) {
    if (existingId) await removePlayerFocusArea(existingId)
    return { error: null }
  }
  const { error } = await supabase.from('player_focus_areas').upsert({ player_id: playerId, category_id: categoryId, note: trimmed, created_by: createdBy }, { onConflict: 'player_id,category_id' })
  if (error) console.error('setPlayerCategoryNote:', error)
  return { error }
}

// Real gap found live (2026-08-01): this used to call add_team_staff,
// which linked an existing account and granted access immediately with no
// consent step. Now creates/refreshes a team_invites row instead --
// nothing is granted until the invited person accepts. Same function name
// kept in the JS layer since every call site's intent ("invite this
// person to the team") hasn't changed, only what happens server-side.
export async function inviteTeamStaff(teamId, { name, role, inviteEmail }) {
  const { firstName, lastName } = splitName(name)
  const { error } = await supabase.rpc('invite_team_staff', { p_team_id: teamId, p_email: inviteEmail, p_first_name: firstName, p_last_name: lastName, p_role: ROLE_VALUES[role] || 'assistant_coach' })
  if (error) console.error('inviteTeamStaff:', error)
  return { error }
}
export async function updateStaff(id, { name, role, inviteEmail }) {
  const { firstName, lastName } = splitName(name)
  const { error } = await supabase.from('team_staff').update({ first_name: firstName, last_name: lastName, role: ROLE_VALUES[role] || 'assistant_coach', invite_email: inviteEmail || null }).eq('id', id)
  if (error) console.error('updateStaff:', error)
  return { error }
}
export async function archiveStaff(id) {
  const { error } = await supabase.from('team_staff').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveStaff:', error)
  return { error }
}
// ── Team invites (pending/declined, requiring explicit accept/decline) ──────
// Mirrors org_invites' own JS wrappers below almost exactly -- same shape,
// same reasoning (fetchPendingTeamInvites is the invitee's view, matched
// against their own verified email; edit/cancel are the sender's-side
// actions, gated server-side on can_manage_team, not the invitee's email).
const TEAM_INVITE_ROLE_LABELS = { head_coach: 'Head Coach', assistant_coach: 'Assistant Coach' }
function mapTeamInviteRow(i, teamsById) {
  const team = teamsById ? teamsById[i.team_id] : null
  return { id: i.id, teamId: i.team_id, teamName: team ? team.name : '', email: i.email, name: (i.first_name + ' ' + (i.last_name || '')).trim(), role: TEAM_INVITE_ROLE_LABELS[i.role] || i.role, status: i.status, createdAt: i.created_at }
}
// Called from fetchLibraryData, same convention as fetchPendingOrgInvites --
// every refreshLibrary() is what surfaces "you've been invited" on Home.
export async function fetchPendingTeamInvites() {
  const { data: userData } = await supabase.auth.getUser()
  const myEmail = userData && userData.user ? userData.user.email : null
  if (!myEmail) return []
  const { data, error } = await supabase.from('team_invites').select('id, team_id, role, created_at, teams(id, name)').eq('status', 'pending').ilike('email', myEmail)
  if (error) { console.error('fetchPendingTeamInvites:', error); return [] }
  return (data || []).map(i => ({ id: i.id, teamId: i.team_id, teamName: i.teams ? i.teams.name : '', role: TEAM_INVITE_ROLE_LABELS[i.role] || i.role, createdAt: i.created_at }))
}
export async function acceptTeamInvite(inviteId) {
  const { error } = await supabase.rpc('accept_team_invite', { p_invite_id: inviteId })
  if (error) console.error('acceptTeamInvite:', error)
  return { error }
}
// T2a copy ("Ask [head coach first name] to make room"). Falls back to a
// neutral phrase rather than failing the notice.
export async function fetchTeamInviteHeadCoachName(inviteId) {
  const { data, error } = await supabase.rpc('get_team_invite_head_coach_name', { p_invite_id: inviteId })
  if (error) { console.error('fetchTeamInviteHeadCoachName:', error); return 'the head coach' }
  return data || 'the head coach'
}
export async function declineTeamInvite(inviteId) {
  const { error } = await supabase.rpc('decline_team_invite', { p_invite_id: inviteId })
  if (error) console.error('declineTeamInvite:', error)
  return { error }
}
// Head-coach-side "Clear" (pending or declined) and "Edit" (fixes a
// typo'd email/name/role, puts it back to pending).
export async function cancelTeamInvite(inviteId) {
  const { error } = await supabase.rpc('cancel_team_invite', { p_invite_id: inviteId })
  if (error) console.error('cancelTeamInvite:', error)
  return { error }
}
export async function editTeamInvite(inviteId, { name, role, inviteEmail }) {
  const { firstName, lastName } = splitName(name)
  const { error } = await supabase.rpc('edit_team_invite', { p_invite_id: inviteId, p_email: inviteEmail, p_first_name: firstName, p_last_name: lastName, p_role: ROLE_VALUES[role] || 'assistant_coach' })
  if (error) console.error('editTeamInvite:', error)
  return { error }
}
export async function markTeamStaffWelcomed(teamStaffId) {
  const { error } = await supabase.rpc('mark_team_staff_welcomed', { p_team_staff_id: teamStaffId })
  if (error) console.error('markTeamStaffWelcomed:', error)
  return { error }
}
export async function leaveTeam(teamId) {
  const { error } = await supabase.rpc('leave_team', { p_team_id: teamId })
  if (error) console.error('leaveTeam:', error)
  return { error }
}
// Home notification mirroring the "you were added to X" welcome card in
// the other direction (direct feedback: leaving used to be silent to the
// head coach). RLS (team_departures_select) already scopes this to teams
// the caller can manage, so no client-side filtering needed beyond the
// unacknowledged check.
export async function fetchPendingTeamDepartures() {
  const { data, error } = await supabase.from('team_departures').select('id, team_id, departed_name, role, left_at, teams(name)').is('acknowledged_at', null).order('left_at', { ascending: false })
  if (error) { console.error('fetchPendingTeamDepartures:', error); return [] }
  return (data || []).map(d => ({ id: d.id, teamId: d.team_id, teamName: d.teams ? d.teams.name : '', departedName: d.departed_name, role: ROLE_LABELS[d.role] || d.role, leftAt: d.left_at }))
}
export async function acknowledgeTeamDeparture(id) {
  const { error } = await supabase.rpc('acknowledge_team_departure', { p_departure_id: id })
  if (error) console.error('acknowledgeTeamDeparture:', error)
  return { error }
}
// Mirrors fetchPendingTeamDepartures exactly, other direction: a head
// coach finding out an invite was accepted, directed to set up Permissions
// for the new coach (direct feedback -- this used to be silent beyond the
// roster growing, same original gap team_departures already closed once).
export async function fetchPendingTeamJoinNotices() {
  const { data, error } = await supabase.from('team_join_notices').select('id, team_id, joined_user_id, joined_name, role, joined_at, teams(name)').is('acknowledged_at', null).order('joined_at', { ascending: false })
  if (error) { console.error('fetchPendingTeamJoinNotices:', error); return [] }
  return (data || []).map(n => ({ id: n.id, teamId: n.team_id, teamName: n.teams ? n.teams.name : '', joinedUserId: n.joined_user_id, joinedName: n.joined_name, role: ROLE_LABELS[n.role] || n.role, joinedAt: n.joined_at }))
}
export async function acknowledgeTeamJoinNotice(id) {
  const { error } = await supabase.rpc('acknowledge_team_join_notice', { p_notice_id: id })
  if (error) console.error('acknowledgeTeamJoinNotice:', error)
  return { error }
}
// Multi-Coach Builder: mirrors fetchPendingTeamJoinNotices exactly, but for
// the assigned coach's own side -- "you've been assigned Station 2" rather
// than the manager-side notices above. RLS (station_assignment_notices_select)
// already scopes this to the caller's own assignments.
export async function fetchPendingStationAssignmentNotices() {
  const { data, error } = await supabase.from('station_assignment_notices').select('id, station_id, practice_id, team_id, station_name, practice_name, created_at, teams(name), practices(scheduled_at, scheduled_duration_minutes, archived_at)').is('acknowledged_at', null).order('created_at', { ascending: false })
  if (error) { console.error('fetchPendingStationAssignmentNotices:', error); return [] }
  // Direct feedback: a delegate who didn't log in until after the practice
  // still got "You've been asked to plan..." -- once the practice has ended
  // (or was deleted) there is nothing left to plan, so the notice is moot.
  // Filtered client-side rather than acknowledged server-side so the row
  // stays as an honest "never seen" record.
  const now = Date.now()
  const stillRelevant = n => {
    const p = n.practices
    if (!p) return true
    if (p.archived_at) return false
    if (!p.scheduled_at) return true
    const endMs = new Date(p.scheduled_at).getTime() + (p.scheduled_duration_minutes || 0) * 60000
    return endMs > now
  }
  return (data || []).filter(stillRelevant).map(n => ({ id: n.id, stationId: n.station_id, practiceId: n.practice_id, teamId: n.team_id, teamName: n.teams ? n.teams.name : '', stationName: n.station_name, practiceName: n.practice_name, createdAt: n.created_at }))
}
export async function acknowledgeStationAssignmentNotice(id) {
  const { error } = await supabase.rpc('acknowledge_station_assignment_notice', { p_notice_id: id })
  if (error) console.error('acknowledgeStationAssignmentNotice:', error)
  return { error }
}
// Personal Home-agenda visibility only -- narrow, self-row-only RPC (see
// migration comment), not an access-control change.
export async function setTeamStaffShowOnHome(teamStaffId, show) {
  const { error } = await supabase.rpc('set_team_staff_show_on_home', { p_team_staff_id: teamStaffId, p_show: show })
  if (error) console.error('setTeamStaffShowOnHome:', error)
  return { error }
}
// Permissions screen (2026-08-01): assistantSharesLibrary is self-service
// (own row only, same narrow shape as setTeamStaffShowOnHome above);
// headCoachSharesLibrary and canBuildPractices are manager-only, gated
// server-side on can_manage_team.
export async function setOwnLibraryShare(teamStaffId, shared) {
  const { error } = await supabase.rpc('set_own_library_share', { p_team_staff_id: teamStaffId, p_shared: shared })
  if (error) console.error('setOwnLibraryShare:', error)
  return { error }
}
export async function setManagerLibraryShare(teamStaffId, shared) {
  const { error } = await supabase.rpc('set_manager_library_share', { p_team_staff_id: teamStaffId, p_shared: shared })
  if (error) console.error('setManagerLibraryShare:', error)
  return { error }
}
// Errors here are real and user-facing (the one-delegate-per-team cap) --
// callers must surface `error.message`, not just log it.
export async function setPracticeDelegate(teamStaffId, canBuild) {
  const { error } = await supabase.rpc('set_practice_delegate', { p_team_staff_id: teamStaffId, p_can_build: canBuild })
  if (error) console.error('setPracticeDelegate:', error)
  return { error }
}
// §5: staff the current user has already added on their OTHER teams, so
// they can tap-to-fill instead of re-typing. Deduped by email; excludes
// the team currently being added to.
// §6: getting-started checklist's last derived step -- has this coach ever
// completed a live session, across any of their teams' practices.
export async function hasCompletedSession(practiceIds) {
  if (!practiceIds || !practiceIds.length) return false
  const { data, error } = await supabase.from('practice_live_sessions').select('id').eq('status', 'completed').in('practice_id', practiceIds).limit(1)
  if (error) { console.error('hasCompletedSession:', error); return false }
  return (data || []).length > 0
}
// Per-practice run state, derived from practice_live_sessions rather than
// stored on the practice itself -- lets History/"already ran" treatment be
// date-agnostic (a practice run this morning counts immediately, not just
// after midnight) and distinguishes a session that finished from one that
// was started and left running/abandoned (no live session row at all means
// it was truly never run). One query per set of practice ids, not per-row.
export async function fetchPracticeRunStatus(practiceIds) {
  if (!practiceIds || !practiceIds.length) return {}
  const { data, error } = await supabase.from('practice_live_sessions').select('practice_id,status').in('practice_id', practiceIds)
  if (error) { console.error('fetchPracticeRunStatus:', error); return {} }
  // Precedence when a practice has several sessions over time: a real finish
  // beats an in-progress run, which beats an aborted one. 'abandoned' is
  // surfaced as its own value (not folded into 'started') so callers can
  // tell an aborted practice apart -- Home uses it to drop an aborted
  // practice from its upcoming list (see HomeScreen's agenda filter).
  const rank = { completed: 3, started: 2, abandoned: 1 }
  const out = {}
  for (const row of data || []) {
    const s = row.status === 'completed' ? 'completed' : row.status === 'abandoned' ? 'abandoned' : 'started'
    if (!out[row.practice_id] || rank[s] > rank[out[row.practice_id]]) out[row.practice_id] = s
  }
  return out
}
export async function fetchStaffSuggestions(coachId, excludeTeamId) {
  const { data, error } = await supabase.from('team_staff').select('first_name, last_name, invite_email, team_id').eq('added_by', coachId).not('invite_email', 'is', null)
  if (error) { console.error('fetchStaffSuggestions:', error); return [] }
  const seen = new Set(), out = []
  for (const r of data || []) {
    if (r.team_id === excludeTeamId) continue
    const email = (r.invite_email || '').toLowerCase()
    if (!email || seen.has(email)) continue
    seen.add(email)
    out.push({ name: (r.first_name + ' ' + r.last_name).trim(), email: r.invite_email })
  }
  return out
}

// ── Library (assets, skill tags, drills, sharing) ─────────────────────────────
const EQUIP_TYPE_TO_OLD = { team_equipment: 'team', player_gear: 'player' }
const OLD_TO_EQUIP_TYPE = { team: 'team_equipment', player: 'player_gear' }

// locationIds empty = travels everywhere (no location restriction); one or
// more = only available at those locations.
function mapAssetRow(a, locationsByAsset) {
  return { id: a.id, name: a.name, type: EQUIP_TYPE_TO_OLD[a.type] || a.type, sport: a.sport, organizationId: a.organization_id, ownerUserId: a.owner_user_id, sourceCatalogId: a.source_catalog_id, locationIds: (locationsByAsset && locationsByAsset[a.id]) || [], acquired: a.acquired !== false, availableToTeamPlanners: !!a.available_to_team_planners }
}
function mapSkillTagRow(t) {
  return { id: t.id, categoryId: t.category_id, scope: t.scope, organizationId: t.organization_id, ownerUserId: t.owner_user_id, name: t.name }
}
function mapDrillRow(a, equipmentByDrill, tagsByDrill, sharesByDrill) {
  return {
    id: a.id, name: a.name, sport: a.sport,
    duration: a.duration_minutes || 10, description: a.description || '', coachingPoints: a.coaching_points || '',
    grouping: a.grouping || 'whole', numGroups: a.num_groups || 2,
    organizationId: a.organization_id, ownerUserId: a.owner_user_id, sharedWithOrganizationIds: (sharesByDrill && sharesByDrill[a.id]) || [],
    sourceCatalogId: a.source_catalog_id,
    copiedFromOwnerUserId: a.copied_from_owner_user_id, copiedFromOrganizationId: a.copied_from_organization_id, copiedFromCatalogId: a.copied_from_catalog_id,
    updatedAt: a.updated_at, position: a.position || 0,
    equipment: equipmentByDrill[a.id] || [],
    skillTagIds: tagsByDrill[a.id] || [],
    isPrivate: !!a.is_private,
  }
}
function mapCatalogRow(c) {
  return { id: c.id, name: c.name, sport: c.sport, publisherName: c.publisher_name, organizationName: c.organization_name, publisherType: c.publisher_type, visibility: c.visibility, description: c.description }
}

export async function fetchLibraryData() {
  const [assetsRes, categoriesRes, tagsRes, drillsRes, equipRes, drillTagsRes, orgsRes, profilesRes, catalogsRes, drillSharesRes, assetLocationsRes, benchmarksRes] = await Promise.all([
    supabase.from('assets').select('*').is('archived_at', null),
    supabase.from('skill_categories').select('*').is('archived_at', null),
    supabase.from('skill_tags').select('*').is('archived_at', null),
    supabase.from('activity_library').select('*').is('archived_at', null).order('position'),
    supabase.from('activity_library_equipment').select('*'),
    supabase.from('drill_tags').select('*'),
    supabase.from('org_staff').select('organization_id, role, organizations(id, name, sports, created_at, color)').is('archived_at', null),
    supabase.from('profiles').select('id, email, first_name, last_name'), // own row + org co-members, per RLS
    supabase.from('content_catalogs').select('*').is('archived_at', null),
    supabase.from('activity_library_org_shares').select('activity_library_id, organization_id'),
    supabase.from('asset_locations').select('*'),
    supabase.from('benchmarks').select('*, benchmark_versions(*)').is('archived_at', null),
  ])
  // Pending org invites (Org Experience handoff Sec 5) -- fetched here too so
  // the existing app-wide refreshLibrary() call is what surfaces "you've
  // been invited" on Home, same as the rest of this function's data.
  const pendingOrgInvites = await fetchPendingOrgInvites()
  // Same reasoning for team-departure notices -- refreshLibrary() is already
  // the one call every "something happened elsewhere" Home banner piggybacks on.
  const pendingTeamDepartures = await fetchPendingTeamDepartures()
  // Same reasoning again for team_invites -- the invitee's own pending
  // invites, surfaced as a real accept/decline card on Home.
  const pendingTeamInvites = await fetchPendingTeamInvites()
  // Same reasoning again for join notices -- the head coach's own
  // notification that an invite was accepted, directing them to Permissions.
  const pendingTeamJoinNotices = await fetchPendingTeamJoinNotices()
  // Multi-Coach Builder: the assigned coach's own "you've been assigned a
  // station" notification, same reasoning as the three above.
  const pendingStationAssignmentNotices = await fetchPendingStationAssignmentNotices()
  if (drillsRes.error) console.error('fetchLibraryData drills:', drillsRes.error)
  if (assetsRes.error) console.error('fetchLibraryData assets:', assetsRes.error)
  // A primary-table failure means the library didn't load -- throw so
  // refreshLibrary keeps its prior state rather than replacing it with
  // empty arrays (see fetchMyTeams).
  const libFail = drillsRes.error || assetsRes.error || categoriesRes.error || tagsRes.error
  if (libFail) throw libFail

  const equipmentByDrill = {}
  for (const e of equipRes.data || []) (equipmentByDrill[e.activity_library_id] ||= []).push(e.asset_id)
  const tagsByDrill = {}
  for (const t of drillTagsRes.data || []) (tagsByDrill[t.activity_library_id] ||= []).push(t.skill_tag_id)
  const sharesByDrill = {}
  for (const s of drillSharesRes.data || []) (sharesByDrill[s.activity_library_id] ||= []).push(s.organization_id)
  const profilesById = {}
  for (const p of profilesRes.data || []) profilesById[p.id] = { name: (p.first_name && p.last_name) ? (p.first_name + ' ' + p.last_name) : (p.email || 'A coach') }
  const locationsByAsset = {}
  for (const al of assetLocationsRes.data || []) (locationsByAsset[al.asset_id] ||= []).push(al.location_id)

  return {
    assets: (assetsRes.data || []).map(a => mapAssetRow(a, locationsByAsset)),
    skillCategories: categoriesRes.data || [],
    skillTags: (tagsRes.data || []).map(mapSkillTagRow),
    activityLibrary: (drillsRes.data || []).map(a => mapDrillRow(a, equipmentByDrill, tagsByDrill, sharesByDrill)),
    myOrgs: (orgsRes.data || []).map(m => ({ id: m.organization_id, name: m.organizations ? m.organizations.name : '', role: m.role, sports: (m.organizations && m.organizations.sports) || [], createdAt: m.organizations ? m.organizations.created_at : null, color: m.organizations ? m.organizations.color : null })),
    pendingOrgInvites,
    pendingTeamDepartures,
    pendingTeamInvites,
    pendingTeamJoinNotices,
    pendingStationAssignmentNotices,
    profilesById,
    catalogs: (catalogsRes.data || []).map(mapCatalogRow),
    benchmarks: (benchmarksRes.data || []).map(mapBenchmark),
  }
}

// acquired defaults true (a coach adding equipment by hand genuinely has
// it); the equipment-mismatch "Add Anyway" path is the one caller that
// passes acquired:false, for a real placeholder the coach hasn't gotten yet.
export async function createAsset(ownerUserId, { name, sport, type, acquired }) {
  const { data, error } = await supabase.from('assets').insert({ name, sport: sport || 'General', type: OLD_TO_EQUIP_TYPE[type] || type || 'team_equipment', owner_user_id: ownerUserId, acquired: acquired !== false }).select().single()
  if (error) console.error('createAsset:', error)
  return { data: data ? mapAssetRow(data) : null, error }
}
// Founder-admin equivalent of createAsset for public-catalog equipment --
// owned by the catalog (source_catalog_id) instead of a coach, per the
// activity_has_owner/asset_has_owner constraint relaxation (no fake system
// account needed).
export async function createCatalogAsset(catalogId, { name, sport, type }) {
  const { data, error } = await supabase.from('assets').insert({ name, sport: sport || 'General', type: OLD_TO_EQUIP_TYPE[type] || type || 'team_equipment', source_catalog_id: catalogId }).select().single()
  if (error) console.error('createCatalogAsset:', error)
  return { data: data ? mapAssetRow(data) : null, error }
}
// Org-owned counterpart -- assets_insert_manage's RLS
// (can_manage_asset_owned) already permits a director inserting with
// organization_id set directly, no RPC needed.
export async function createOrgAsset(organizationId, { name, sport, type, acquired }) {
  const { data, error } = await supabase.from('assets').insert({ name, sport: sport || 'General', type: OLD_TO_EQUIP_TYPE[type] || type || 'team_equipment', organization_id: organizationId, acquired: acquired !== false }).select().single()
  if (error) console.error('createOrgAsset:', error)
  return { data: data ? mapAssetRow(data) : null, error }
}
export async function updateAsset(id, { name, sport, acquired }) {
  const row = { name, sport }
  if (acquired !== undefined) row.acquired = acquired
  const { error } = await supabase.from('assets').update(row).eq('id', id)
  if (error) console.error('updateAsset:', error)
  return { error }
}
// Full replace, same as replaceEquipment -- empty locationIds means "travels
// everywhere" (no restriction), matched by simply having no rows.
export async function setAssetLocations(assetId, locationIds) {
  await supabase.from('asset_locations').delete().eq('asset_id', assetId)
  const ids = (locationIds || []).filter(Boolean)
  if (ids.length) {
    const { error } = await supabase.from('asset_locations').insert(ids.map(location_id => ({ asset_id: assetId, location_id })))
    if (error) console.error('setAssetLocations:', error)
  }
}
export async function archiveAsset(id) {
  const { error } = await supabase.from('assets').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveAsset:', error)
  return { error }
}
// Same shape as setLocationTeamAvailability: an owner-only opt-in that lets
// this coach's own equipment be picked (and linked) by a delegate planning
// for a team they're both on. Off by default -- a coach's equipment is not
// exposed to co-coaches just because they share a roster. Owner-only is
// enforced inside set_asset_team_availability itself.
export async function setAssetTeamAvailability(assetId, available) {
  const { error } = await supabase.rpc('set_asset_team_availability', { p_asset_id: assetId, p_available: available })
  if (error) console.error('setAssetTeamAvailability:', error)
  return { error }
}

export async function createSkillTag(ownerUserId, { categoryId, name }) {
  const { data, error } = await supabase.from('skill_tags').insert({ category_id: categoryId, scope: 'coach', owner_user_id: ownerUserId, name }).select().single()
  if (error) console.error('createSkillTag:', error)
  return { data: data ? mapSkillTagRow(data) : null, error }
}
// Org-owned counterpart -- skill_tags_insert_scoped's RLS already has a
// scope='org' + is_org_admin(organization_id) branch, no RPC needed.
// skill_tag_scope_matches_owner requires owner_user_id null when scope='org'.
export async function createOrgSkillTag(organizationId, { categoryId, name }) {
  const { data, error } = await supabase.from('skill_tags').insert({ category_id: categoryId, scope: 'org', organization_id: organizationId, name }).select().single()
  if (error) console.error('createOrgSkillTag:', error)
  return { data: data ? mapSkillTagRow(data) : null, error }
}
export async function archiveSkillTag(id) {
  const { error } = await supabase.from('skill_tags').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveSkillTag:', error)
  return { error }
}
// Same RLS policy as archiveSkillTag (skill_tags_update_manage) covers any
// column, not just archived_at -- a coach/org-admin can rename their own
// tag, a founder-admin can rename a global one.
export async function renameSkillTag(id, name) {
  const { error } = await supabase.from('skill_tags').update({ name }).eq('id', id)
  if (error) console.error('renameSkillTag:', error)
  return { error }
}
// Founder-admin only (RLS: skill_tags_insert_scoped requires is_admin() for
// scope='global') -- shared by every coach, unlike a personal scope='coach' tag.
export async function createGlobalSkillTag({ categoryId, name }) {
  const { data, error } = await supabase.from('skill_tags').insert({ category_id: categoryId, scope: 'global', name }).select().single()
  if (error) console.error('createGlobalSkillTag:', error)
  return { data: data ? mapSkillTagRow(data) : null, error }
}
// skill_categories: curated taxonomy, admin-only (RLS). archived_at exists
// specifically so "remove" is a soft archive, not a hard delete that would
// cascade-drop every tag underneath.
export async function createSkillCategory({ sport, name, sortOrder }) {
  const { data, error } = await supabase.from('skill_categories').insert({ sport, name, sort_order: sortOrder || 0 }).select().single()
  if (error) console.error('createSkillCategory:', error)
  return { data, error }
}
export async function archiveSkillCategory(id) {
  const { error } = await supabase.from('skill_categories').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveSkillCategory:', error)
  return { error }
}
// Idempotent (checked server-side) -- safe to call on every sign-in so a
// coach picks up starter tags for any sport/category added after their
// account was created, not just the ones seeded at signup.
export async function ensureDefaultSkillTags(coachId) {
  const { error } = await supabase.rpc('seed_default_skill_tags_for_coach', { p_coach_id: coachId })
  if (error) console.error('ensureDefaultSkillTags:', error)
  return { error }
}

async function syncDrillEquipment(drillId, assetIds) {
  const { data: existing } = await supabase.from('activity_library_equipment').select('id, asset_id').eq('activity_library_id', drillId)
  const existingIds = new Set((existing || []).map(e => e.asset_id))
  const wantIds = new Set(assetIds)
  const toAdd = assetIds.filter(id => !existingIds.has(id))
  const toRemove = (existing || []).filter(e => !wantIds.has(e.asset_id)).map(e => e.id)
  if (toAdd.length) {
    const { error } = await supabase.from('activity_library_equipment').insert(toAdd.map(asset_id => ({ activity_library_id: drillId, asset_id })))
    if (error) { console.error('syncDrillEquipment insert:', error); return { error } }
  }
  if (toRemove.length) {
    const { error } = await supabase.from('activity_library_equipment').delete().in('id', toRemove)
    if (error) { console.error('syncDrillEquipment delete:', error); return { error } }
  }
  return {}
}
// Multiple skill tags per drill: activity_library has no skill_tag_id column
// at all, it's exclusively the drill_tags join table (mirrors player focus
// areas), so this already syncs an arbitrary-length array both ways. What
// was actually silently broken here was errors on the insert/delete going
// unchecked -- a rejected write (RLS, bad id, etc.) looked identical to a
// successful save, so the modal closed as if the tags had persisted.
async function syncDrillTags(drillId, tagIds) {
  const { data: existing } = await supabase.from('drill_tags').select('id, skill_tag_id').eq('activity_library_id', drillId)
  const existingIds = new Set((existing || []).map(e => e.skill_tag_id))
  const wantIds = new Set(tagIds)
  const toAdd = tagIds.filter(id => !existingIds.has(id))
  const toRemove = (existing || []).filter(e => !wantIds.has(e.skill_tag_id)).map(e => e.id)
  if (toAdd.length) {
    const { error } = await supabase.from('drill_tags').insert(toAdd.map(skill_tag_id => ({ activity_library_id: drillId, skill_tag_id })))
    if (error) { console.error('syncDrillTags insert:', error); return { error } }
  }
  if (toRemove.length) {
    const { error } = await supabase.from('drill_tags').delete().in('id', toRemove)
    if (error) { console.error('syncDrillTags delete:', error); return { error } }
  }
  return {}
}

// One atomic RPC -- the activity_library row plus every equipment and tag
// link in a single transaction -- instead of insert-then-sync-then-sync.
// The old path committed the drill row first, so an RLS rejection on an
// equipment link (e.g. an asset the coach can see but not link) left an
// orphan row behind and the modal, still open on a generic error, retried
// straight into a duplicate. A real production report ended with ~5
// near-identical rows. See 20260901000100_atomic_drill_write.sql.
export async function createDrill(ownerUserId, { name, sport, duration, description, coachingPoints, grouping, numGroups, equipment, skillTagIds }) {
  const { data, error } = await supabase.rpc('create_drill_with_equipment', {
    p_owner_user_id: ownerUserId,
    p_name: name,
    p_sport: sport || 'General',
    p_duration_minutes: duration || null,
    p_description: description || null,
    p_coaching_points: coachingPoints || null,
    p_grouping: grouping || 'whole',
    p_num_groups: numGroups || null,
    p_equipment_asset_ids: (equipment || []).filter(Boolean),
    p_skill_tag_ids: (skillTagIds || []).filter(Boolean),
  })
  if (error) { console.error('createDrill:', error); return { error } }
  return { data: { id: data } }
}
// Drag-to-reorder needs an arbitrary move (index 0 to index 5), not just an
// adjacent swap -- orderedIds is the full new order for whatever subset was
// reordered (e.g. one sport's drills within My Library), positions rewritten
// to match that order's indices.
export async function reorderDrills(orderedIds) {
  await Promise.all(orderedIds.map((id, i) => supabase.from('activity_library').update({ position: i }).eq('id', id)))
}
// Excludes a drill from the default team_staff-peer sharing (rostered
// assistants/head coaches with a library-sharing toggle on) -- separate
// axis from organization sharing (setDrillOrgShares' explicit opt-in list),
// which this does not touch. Deliberately its own small setter rather than
// folded into updateDrill, which always writes every field it's passed --
// safer than requiring every future updateDrill caller to remember to
// carry isPrivate through untouched.
export async function setDrillPrivate(id, isPrivate) {
  const { error } = await supabase.from('activity_library').update({ is_private: isPrivate }).eq('id', id)
  if (error) console.error('setDrillPrivate:', error)
  return { error }
}
// Atomic counterpart to createDrill (see 20260901000100). A null/undefined
// equipment or skillTagIds arg means "leave that relation untouched" --
// same contract the old syncDrill* branches had via `if (equipment)` --
// while any array (including an empty one) is the full desired set.
export async function updateDrill(id, { name, sport, duration, description, coachingPoints, grouping, numGroups, equipment, skillTagIds }) {
  const { error } = await supabase.rpc('update_drill_with_equipment', {
    p_drill_id: id,
    p_name: name,
    p_sport: sport || 'General',
    p_duration_minutes: duration || null,
    p_description: description || null,
    p_coaching_points: coachingPoints || null,
    p_grouping: grouping || 'whole',
    p_num_groups: numGroups || null,
    p_equipment_asset_ids: equipment == null ? null : equipment.filter(Boolean),
    p_skill_tag_ids: skillTagIds == null ? null : skillTagIds.filter(Boolean),
  })
  if (error) { console.error('updateDrill:', error); return { error } }
  return {}
}
export async function archiveDrill(id) {
  const { error } = await supabase.from('activity_library').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveDrill:', error)
  return { error }
}
async function nextCatalogDrillPosition(catalogId) {
  const { data } = await supabase.from('activity_library').select('position').eq('source_catalog_id', catalogId).order('position', { ascending: false }).limit(1)
  return data && data.length ? data[0].position + 1 : 0
}
// Founder-admin drill CRUD for public-catalog drills -- same shape as
// createDrill/updateDrill/archiveDrill, but owned by the catalog
// (source_catalog_id) instead of a coach. Reuses syncDrillEquipment/
// syncDrillTags unchanged; RLS (can_link_asset_to_activity/
// can_link_tag_to_activity) restricts these drills to that same catalog's
// own equipment and scope='global' tags only.
export async function createCatalogDrill(catalogId, { name, sport, duration, description, coachingPoints, grouping, numGroups, equipment, skillTagIds }) {
  const position = await nextCatalogDrillPosition(catalogId)
  const { data, error } = await supabase.from('activity_library').insert({
    source_catalog_id: catalogId, name, sport: sport || 'General', duration_minutes: duration || null,
    description: description || null, coaching_points: coachingPoints || null,
    grouping: grouping || 'whole', num_groups: numGroups || null, position,
  }).select().single()
  if (error) { console.error('createCatalogDrill:', error); return { error } }
  if (equipment && equipment.length) { const r = await syncDrillEquipment(data.id, equipment); if (r.error) return { data, error: r.error } }
  if (skillTagIds && skillTagIds.length) { const r = await syncDrillTags(data.id, skillTagIds); if (r.error) return { data, error: r.error } }
  return { data }
}
export async function updateCatalogDrill(id, { name, sport, duration, description, coachingPoints, grouping, numGroups, equipment, skillTagIds }) {
  const { error } = await supabase.from('activity_library').update({
    name, sport: sport || 'General', duration_minutes: duration || null,
    description: description || null, coaching_points: coachingPoints || null,
    grouping: grouping || 'whole', num_groups: numGroups || null,
  }).eq('id', id)
  if (error) { console.error('updateCatalogDrill:', error); return { error } }
  if (equipment) { const r = await syncDrillEquipment(id, equipment); if (r.error) return { error: r.error } }
  if (skillTagIds) { const r = await syncDrillTags(id, skillTagIds); if (r.error) return { error: r.error } }
  return {}
}
export async function archiveCatalogDrill(id) {
  return archiveDrill(id)
}
// Full replace, not a toggle: pass the complete set of org ids this drill
// should be shared with (empty array = make private). A drill can be
// shared into more than one org (a coach may be director of one org while
// coaching a team in another), so this can't be a single id like the old
// single-org column was.
export async function setDrillOrgShares(drillId, organizationIds) {
  const { error } = await supabase.rpc('set_drill_org_shares', { p_drill_ids: [drillId], p_organization_ids: organizationIds || [] })
  if (error) console.error('setDrillOrgShares:', error)
  return { error }
}

// Copy semantics (addendum, "recurring bug" section): copying a shared drill
// into your own library must NOT reference the sharer's asset rows. Resolve
// by name+type into the recipient's own pool -- match an existing asset, or
// inline-create one, exactly like the "type a new one" picker behavior.
// Mode-aware (Phase 2): a director copying a drill while in Org mode lands
// it in the org's library (organization_id set, owner_user_id null) and
// resolves equipment against the org's own asset pool, not the director's
// personal one -- matches every other "which pool does this write land in"
// decision this session (Roster/Goals/Schedule via canManageTeamInMode,
// equipment creation via createOrgAsset). Coach mode (or no mode passed,
// for callers that predate this) keeps the original personal-library behavior.
// Pure, synchronous, no DB call -- given a drill's raw equipment (asset ids
// from wherever it's currently owned) and the caller's own already-loaded
// pool, which items have no name+type match. Used by both equipment-
// mismatch dialogs (library-copy and add-to-practice) to decide whether to
// show the dialog at all, and what to list in it, before anything is
// written.
// An acquired:false match doesn't count as "you have this" -- a coach who
// chose "Add Anyway" on a previous copy/add still needs to see the mismatch
// dialog again for that same drill until they actually mark it acquired,
// not just once, silently, forever.
export function findMissingEquipment(equipmentIds, sourceAssetsById, ownPool) {
  const missing = []
  for (const assetId of equipmentIds || []) {
    const source = sourceAssetsById && sourceAssetsById[assetId]
    if (!source) continue
    const hasMatch = ownPool.some(a => a.name.toLowerCase() === source.name.toLowerCase() && a.type === source.type && a.acquired !== false)
    if (!hasMatch) missing.push(source)
  }
  return missing
}
// Shared by copyDrillToMyLibrary and the Builder's add-to-practice
// equipment resolution (2026-08-01) -- given a drill's raw equipment ids
// and the caller's own pool, matches by name+type, mutating `pool` as it
// creates so repeated calls in the same pass see what was just added.
// Direct feedback: "Add Anyway" used to just drop an unmatched item from
// the resolved list entirely, silently losing the fact the drill ever
// called for it -- createMissing now only controls whether the created
// asset is immediately marked acquired, never whether it gets created at
// all, so the reference (and the "you still need this" signal) survives
// either choice.
async function resolveEquipmentAgainstPool(equipmentIds, sourceAssetsById, pool, { ownerUserId, mode, createMissing }) {
  const isOrgMode = mode && mode.type === 'org'
  const resolvedIds = []
  for (const assetId of equipmentIds || []) {
    const source = sourceAssetsById && sourceAssetsById[assetId]
    if (!source) continue
    // Already the caller's own asset, just not yet marked acquired -- this
    // is the Builder add-to-practice case, where the drill (already copied
    // into this coach's own library) references their own placeholder
    // asset directly. Update it in place instead of creating a duplicate
    // row with the same name; "Add Equipment" marks it acquired, "Add
    // Anyway" leaves it exactly as it was.
    const isOwnAsset = isOrgMode ? source.organizationId === mode.orgId : source.ownerUserId === ownerUserId
    if (isOwnAsset) {
      if (createMissing && source.acquired === false) await updateAsset(source.id, { acquired: true })
      resolvedIds.push(source.id)
      continue
    }
    const match = pool.find(a => a.name.toLowerCase() === source.name.toLowerCase() && a.type === source.type && a.acquired !== false)
    if (match) { resolvedIds.push(match.id); continue }
    const { data: newAsset } = isOrgMode
      ? await createOrgAsset(mode.orgId, { name: source.name, sport: source.sport, type: source.type, acquired: createMissing })
      : await createAsset(ownerUserId, { name: source.name, sport: source.sport, type: source.type, acquired: createMissing })
    if (newAsset) { resolvedIds.push(newAsset.id); pool.push(newAsset) }
  }
  return resolvedIds
}
// Builder's add-to-practice equipment-mismatch dialog: resolves a drill's
// equipment against the coach's own pool, matching what's already there and
// (if createMissingEquipment) creating the rest -- always into the coach's
// own personal pool, never org-scoped, since BuilderScreen doesn't track
// Coach/Org mode at all today (a coach's own equipment already satisfies
// can_link_asset_to_practice_activity's RLS for any team they can build
// for, so this doesn't need mode-awareness to be correct). Returns asset
// ids that belong to the coach (or were already theirs) -- never a foreign
// id that RLS would silently reject linking, which is what addAct used to
// copy verbatim before this existed.
export async function resolveDrillEquipmentForCoach(coachId, equipmentIds, sourceAssetsById, ownPool, createMissingEquipment) {
  return resolveEquipmentAgainstPool(equipmentIds, sourceAssetsById, ownPool, { ownerUserId: coachId, mode: null, createMissing: createMissingEquipment })
}
export async function copyDrillToMyLibrary(ownerUserId, sourceDrill, sourceAssetsById, sourceSkillTagsById, mode, { createMissingEquipment = true } = {}) {
  const isOrgMode = mode && mode.type === 'org'
  const { data: created, error } = await supabase.from('activity_library').insert({
    owner_user_id: isOrgMode ? null : ownerUserId, organization_id: isOrgMode ? mode.orgId : null,
    name: sourceDrill.name, sport: sourceDrill.sport,
    duration_minutes: sourceDrill.duration || null, description: sourceDrill.description || null,
    coaching_points: sourceDrill.coachingPoints || null, grouping: sourceDrill.grouping || 'whole',
    num_groups: sourceDrill.numGroups || null,
    copied_from_owner_user_id: sourceDrill.ownerUserId || null,
    copied_from_organization_id: sourceDrill.organizationId || null,
    copied_from_catalog_id: sourceDrill.sourceCatalogId || null,
  }).select().single()
  if (error) { console.error('copyDrillToMyLibrary:', error); return { error } }

  const equipmentIds = sourceDrill.equipment || []
  if (equipmentIds.length) {
    const poolQuery = isOrgMode
      ? supabase.from('assets').select('*').eq('organization_id', mode.orgId).is('archived_at', null)
      : supabase.from('assets').select('*').eq('owner_user_id', ownerUserId).is('archived_at', null)
    const { data: poolAssets } = await poolQuery
    const pool = (poolAssets || []).map(mapAssetRow)
    const resolvedIds = await resolveEquipmentAgainstPool(equipmentIds, sourceAssetsById, pool, { ownerUserId, mode, createMissing: createMissingEquipment })
    if (resolvedIds.length) await syncDrillEquipment(created.id, resolvedIds)
  }
  // Coach/org-scoped tags deliberately not copied -- they'd never transfer
  // meaningfully outside their owner/org. scope='global' tags mean the same
  // thing to every coach, though (public-catalog drills use these
  // exclusively), so those DO copy -- spec §2.5.
  const tagIds = (sourceDrill.skillTagIds || []).filter(id => {
    const t = sourceSkillTagsById && sourceSkillTagsById[id]
    return t && t.scope === 'global'
  })
  if (tagIds.length) await syncDrillTags(created.id, tagIds)
  return { data: created }
}

// ── Locations ──────────────────────────────────────────────────────────────────
export async function fetchLocations() {
  const [locsRes, subsRes] = await Promise.all([
    supabase.from('locations').select('*').is('archived_at', null),
    supabase.from('sublocations').select('*').is('archived_at', null),
  ])
  if (locsRes.error) { console.error('fetchLocations:', locsRes.error); throw locsRes.error }
  return (locsRes.data || []).map(l => ({
    id: l.id, name: l.name, organizationId: l.organization_id, ownerUserId: l.owner_user_id,
    availableToTeamPlanners: !!l.available_to_team_planners,
    sublocations: (subsRes.data || []).filter(s => s.location_id === l.id).map(s => ({ id: s.id, name: s.name })),
  }))
}
// Delegated Planning spec (Section 4): using a coach-owned location in one
// shared practice must not, by itself, make it reusable for a delegate's
// future planning -- that's this separate, explicit opt-in. Owner-only
// (set_location_team_availability's own RLS check); org-owned locations
// never need this since can_use_location_for_team already falls back to
// can_access_location for those.
export async function setLocationTeamAvailability(locationId, available) {
  const { error } = await supabase.rpc('set_location_team_availability', { p_location_id: locationId, p_available: available })
  if (error) console.error('setLocationTeamAvailability:', error)
  return { error }
}
export async function createLocation(ownerUserId, name) {
  const { data, error } = await supabase.from('locations').insert({ owner_user_id: ownerUserId, name }).select().single()
  if (error) console.error('createLocation:', error)
  return { data: data ? { id: data.id, name: data.name, ownerUserId: data.owner_user_id, sublocations: [] } : null, error }
}
// Org-owned counterpart -- locations_insert_manage's RLS (can_manage_owned)
// already permits a director inserting with organization_id set directly,
// no RPC needed, same as createOrganization.
export async function createOrgLocation(organizationId, name) {
  const { data, error } = await supabase.from('locations').insert({ organization_id: organizationId, name }).select().single()
  if (error) console.error('createOrgLocation:', error)
  return { data: data ? { id: data.id, name: data.name, organizationId: data.organization_id, sublocations: [] } : null, error }
}
export async function updateLocation(id, name) {
  const { error } = await supabase.from('locations').update({ name }).eq('id', id)
  if (error) console.error('updateLocation:', error)
  return { error }
}
export async function archiveLocation(id) {
  const { error } = await supabase.from('locations').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveLocation:', error)
  return { error }
}
export async function createSublocation(locationId, name) {
  const { error } = await supabase.from('sublocations').insert({ location_id: locationId, name })
  if (error) console.error('createSublocation:', error)
  return { error }
}
export async function updateSublocation(id, name) {
  const { error } = await supabase.from('sublocations').update({ name }).eq('id', id)
  if (error) console.error('updateSublocation:', error)
  return { error }
}
export async function archiveSublocation(id) {
  const { error } = await supabase.from('sublocations').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveSublocation:', error)
  return { error }
}

// ── Practice / template trees ─────────────────────────────────────────────────
// Both practices and templates share the same activities-tree shape used
// throughout ActConfig/StationConfig/ChecklistConfig/Builder/TemplateWorkspace
// -- the local editing UX never changes, only how it's persisted. A local
// activity/station id is either a real DB uuid (already-saved row) or a
// short client-generated id from uid() (never saved yet); the two are never
// ambiguous since uid() never produces UUID-shaped strings.
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const isDbId = id => UUID_RE.test(id || '')

const browserTz = () => Intl.DateTimeFormat().resolvedOptions().timeZone

// Practice times must always read as the TEAM's local wall-clock time, not
// the viewing device's -- a coach traveling shouldn't see practice times
// shift. teams.timezone is nullable (older rows), so both directions fall
// back to the browser's zone when unset.
export function teamLocalToScheduledAt(date, time, timeZone) {
  if (!date) return null
  const tz = timeZone || browserTz()
  const [y, mo, d] = date.split('-').map(Number)
  const [hh, mm] = (time || '00:00').split(':').map(Number)
  // Double-conversion trick: format a UTC guess in the target zone, measure
  // how far off that reading is from the guess, then correct by that delta.
  // Intl resolves the real offset for this specific date, so DST just works.
  const utcGuess = new Date(Date.UTC(y, mo - 1, d, hh, mm))
  const parts = new Intl.DateTimeFormat('en-US', { timeZone: tz, hour12: false, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' }).formatToParts(utcGuess)
  const get = t => parseInt(parts.find(p => p.type === t).value, 10)
  const tzAsUtc = Date.UTC(get('year'), get('month') - 1, get('day'), get('hour') % 24, get('minute'), get('second'))
  const offset = tzAsUtc - utcGuess.getTime()
  return new Date(utcGuess.getTime() - offset).toISOString()
}
function scheduledAtToTeamLocal(iso, timeZone) {
  if (!iso) return { date: '', startTime: '' }
  const tz = timeZone || browserTz()
  const parts = new Intl.DateTimeFormat('en-CA', { timeZone: tz, hour12: false, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' }).formatToParts(new Date(iso))
  const get = t => parts.find(p => p.type === t).value
  return { date: `${get('year')}-${get('month')}-${get('day')}`, startTime: `${get('hour')}:${get('minute')}` }
}

function mapActivityRow(a, equipByAct, itemsByAct, stationBlocksByAct, stationsByBlock, stationEquipByStation) {
  const base = {
    id: a.id, type: a.type, name: a.name || '', duration: a.duration_minutes || 10,
    description: a.description || '', coachingPoints: a.coaching_points || '',
    grouping: a.grouping || 'whole', numGroups: a.num_groups || 2,
    groupAssignments: a.group_assignments || null,
    coachId: a.team_staff_id || '', helperName: a.helper_name || '', sublocationId: a.sublocation_id || '',
    sublocationNameSnapshot: a.sublocation_name_snapshot || null,
    libraryId: a.library_activity_id || null,
    equipment: equipByAct[a.id] || [],
    benchmarkId: a.benchmark_id || null,
    benchmarkVersionId: a.benchmark_version_id || null,
  }
  if (a.type === 'checklist') {
    base.items = (itemsByAct[a.id] || []).map(it => ({ id: it.id, text: it.text }))
    base.notes = base.description
  }
  if (a.type === 'scrimmage') {
    // Whole config + generated board ride jsonb on the activity row -- no
    // child tables (unlike a station block). scrimmage_rounds is
    // practices-only; a template row simply won't have the column/value.
    base.scrimmageConfig = a.scrimmage_config || null
    base.scrimmageRounds = a.scrimmage_rounds || null
  }
  if (a.type === 'station_block') {
    const block = (stationBlocksByAct[a.id] || [])[0]
    base.rotate = block ? block.rotate : true
    base.stationDuration = block ? Math.round((block.station_duration_seconds || 600) / 60) : 10
    base.transitionDuration = block ? Math.round((block.transition_duration_seconds || 120) / 60) : 2
    const stations = block ? (stationsByBlock[block.id] || []) : []
    base.stations = stations.map(st => ({
      id: st.id, name: st.name || '', activityName: st.name || '',
      coachId: st.team_staff_id || '', helperName: st.helper_name || '', sublocationId: st.sublocation_id || '',
      sublocationNameSnapshot: st.sublocation_name_snapshot || null,
      description: st.description || '',
      coachingPoints: st.coaching_points || '', libraryId: st.library_activity_id || null,
      benchmarkId: st.benchmark_id || null, benchmarkVersionId: st.benchmark_version_id || null,
      benchmarkSharedOccurrence: !!st.benchmark_shared_occurrence,
      equipment: stationEquipByStation[st.id] || [], playerGear: '',
      assignments: st.assignments || [], groupLabel: st.group_label || '',
      grouping: st.grouping || 'whole', numGroups: st.num_groups || 2,
      stationUpdatedAt: st.station_updated_at || null, stationUpdatedBy: st.station_updated_by || null,
      // Distinct from coachId (who leads this station live) -- who's been
      // asked to plan its own content. See the delegated_to migration
      // comment for why these are two separate fields, not one.
      delegatedTo: st.delegated_to || '',
    }))
  }
  return base
}

// teamId is optional -- omitted, this fetches every one of the coach's
// practices (Home/My Week's cross-team agenda needs that); passed, it scopes
// the practices query itself to that team (handoff §4.4 "at minimum, scope
// fetchPracticesFull by team" -- the join tables below are still fetched
// unscoped and filtered client-side via actsByPractice, same as before;
// a fully bounded query across every join is flagged as a later gap, not
// required for this milestone).
export async function fetchPracticesFull(teamId) {
  let practicesQuery = supabase.from('practices').select('*').is('archived_at', null)
  if (teamId) practicesQuery = practicesQuery.eq('team_id', teamId)
  const [practicesRes, actsRes, equipRes, itemsRes, blocksRes, stationsRes, stationEquipRes, teamsRes] = await Promise.all([
    practicesQuery,
    supabase.from('practice_activities').select('*').is('archived_at', null),
    supabase.from('practice_activity_equipment').select('*'),
    supabase.from('practice_activity_checklist_items').select('*').order('position'),
    supabase.from('station_blocks').select('*'),
    supabase.from('stations').select('*').is('archived_at', null).order('position'),
    supabase.from('station_equipment').select('*'),
    supabase.from('teams').select('id,timezone'),
  ])
  if (practicesRes.error) { console.error('fetchPracticesFull:', practicesRes.error); throw practicesRes.error }
  const tzByTeam = {}
  for (const t of teamsRes.data || []) tzByTeam[t.id] = t.timezone
  const equipByAct = {}
  for (const e of equipRes.data || []) (equipByAct[e.practice_activity_id] ||= []).push(e.asset_id)
  const itemsByAct = {}
  for (const it of itemsRes.data || []) (itemsByAct[it.practice_activity_id] ||= []).push(it)
  const blocksByAct = {}
  for (const b of blocksRes.data || []) (blocksByAct[b.practice_activity_id] ||= []).push(b)
  const stationsByBlock = {}
  for (const s of stationsRes.data || []) (stationsByBlock[s.station_block_id] ||= []).push(s)
  const stationEquipByStation = {}
  for (const se of stationEquipRes.data || []) (stationEquipByStation[se.station_id] ||= []).push(se.asset_id)

  const actsByPractice = {}
  for (const a of (actsRes.data || []).sort((x, y) => x.position - y.position)) (actsByPractice[a.practice_id] ||= []).push(a)

  return (practicesRes.data || []).map(p => {
    const { date, startTime } = scheduledAtToTeamLocal(p.scheduled_at, tzByTeam[p.team_id])
    const activities = (actsByPractice[p.id] || []).map(a => mapActivityRow(a, equipByAct, itemsByAct, blocksByAct, stationsByBlock, stationEquipByStation))
    return {
      id: p.id, teamId: p.team_id, locationId: p.location_id || '', sublocationId: p.sublocation_id || '',
      locationNameSnapshot: p.location_name_snapshot || null, locationAddressSnapshot: p.location_address_snapshot || null,
      date, startTime, status: p.status, scheduledDurationMinutes: p.scheduled_duration_minutes || null,
      prePracticeNotes: p.pre_practice_notes ?? null,
      seriesId: p.series_id || null, durMin: sumMinsLocal(activities), activities,
      createdBy: p.created_by || null, lastEditedBy: p.last_edited_by || null,
    }
  })
}

function sumMinsLocal(acts) {
  return (acts || []).reduce((s, a) => {
    if (a.type === 'station_block') return s + a.stations.length * (a.stationDuration || 0) + Math.max(0, a.stations.length - 1) * (a.rotate !== false ? (a.transitionDuration || 0) : 0)
    return s + (a.duration || 0)
  }, 0)
}

// Full replace-all sync for a join/list table scoped to one parent row --
// simplest robust approach for explicit-Save-button data (not live-typing),
// matching the size of these lists (a handful of equipment/items per activity).
// Direct feedback (real bug found investigating a Save-as-Template failure):
// neither of these checked `.error` at all -- a rejected equipment/checklist
// write (e.g. RLS declining to link an asset the caller can view but not
// attach -- see can_link_asset_to_template_activity below) silently
// vanished with no signal anywhere, not even into saveActivityTree's own
// {errors} array. Now returns {error} so the caller can decide whether to
// surface it.
async function replaceEquipment(table, fkCol, parentId, assetIds) {
  const del = await supabase.from(table).delete().eq(fkCol, parentId)
  if (del.error) return { error: del.error }
  const ids = (assetIds || []).filter(Boolean)
  if (ids.length) {
    const { error } = await supabase.from(table).insert(ids.map(asset_id => ({ [fkCol]: parentId, asset_id })))
    if (error) return { error }
  }
  return { error: null }
}
async function replaceChecklistItems(table, fkCol, parentId, items) {
  const del = await supabase.from(table).delete().eq(fkCol, parentId)
  if (del.error) return { error: del.error }
  const list = (items || []).filter(it => it.text && it.text.trim())
  if (list.length) {
    const { error } = await supabase.from(table).insert(list.map((it, i) => ({ [fkCol]: parentId, position: i, text: it.text.trim() })))
    if (error) return { error }
  }
  return { error: null }
}

// Direct feedback (real bug found investigating "Save as Template produced
// a blank station block"): every insert/update in this loop already logged
// its own error to the console via `continue`, but the caller (savePracticeTree/
// saveTemplateTree) had no way to know anything failed -- a station-row
// insert that silently failed (RLS/FK/etc.) still left the surrounding
// UI reporting "Saved"/"Saved as Template" with a station block that
// quietly ended up with zero real station rows. Same root-cause shape
// already documented once in this file (drill/equipment tag sync not
// checking `.error`) -- collect every failure here and let the caller
// surface it instead of asserting success over missing data.
async function saveActivityTree({ parentIdCol, parentId, activities, activityTable, equipTable, itemsTable, blockTable, stationTable, stationEquipTable, teamScoped }) {
  const { data: existingActs } = await supabase.from(activityTable).select('id').eq(parentIdCol, parentId).is('archived_at', null)
  const keepActIds = new Set()
  const errors = []

  // Practice-history durability (Delegated Planning spec, Edge Case F):
  // practice_activities/stations get a one-time-per-save snapshot of the
  // source drill's current tags and area name, so Goals & Insights
  // attribution and display survive the source drill/sublocation later
  // being deleted -- teamScoped is only true for practices (never
  // templates, which don't have these columns and don't feed Goals &
  // Insights). Batched once per save rather than per-row.
  let tagSnapshotByLibraryId = {}
  let subNameById = {}
  let tagsByBenchmarkVersionId = {}
  if (teamScoped) {
    const libraryIds = new Set()
    const sublocationIds = new Set()
    const benchmarkVersionIds = new Set()
    for (const act of activities) {
      if (act.libraryId) libraryIds.add(act.libraryId)
      if (act.sublocationId) sublocationIds.add(act.sublocationId)
      if (act.benchmarkVersionId) benchmarkVersionIds.add(act.benchmarkVersionId)
      for (const st of (act.stations || [])) {
        if (st.libraryId) libraryIds.add(st.libraryId)
        if (st.sublocationId) sublocationIds.add(st.sublocationId)
        if (st.benchmarkVersionId) benchmarkVersionIds.add(st.benchmarkVersionId)
      }
    }
    if (libraryIds.size) {
      const { data: tagRows } = await supabase.from('drill_tags').select('activity_library_id,skill_tag_id').in('activity_library_id', Array.from(libraryIds))
      for (const r of (tagRows || [])) (tagSnapshotByLibraryId[r.activity_library_id] ||= []).push(r.skill_tag_id)
    }
    if (sublocationIds.size) {
      const { data: subRows } = await supabase.from('sublocations').select('id,name').in('id', Array.from(sublocationIds))
      for (const r of (subRows || [])) subNameById[r.id] = r.name
    }
    // A benchmark activity/station has no library drill, so its skill tags
    // live on the pinned protocol version. Writing them into tag_snapshot is
    // what makes Goals & Insights attribution work with no SQL change, the
    // same mechanism scrimmage uses (the library_activity_id IS NULL AND
    // tag_snapshot IS NOT NULL branch in the attribution helpers).
    if (benchmarkVersionIds.size) {
      const { data: bvRows } = await supabase.from('benchmark_versions').select('id,skill_tag_ids').in('id', Array.from(benchmarkVersionIds))
      for (const r of (bvRows || [])) tagsByBenchmarkVersionId[r.id] = r.skill_tag_ids || []
    }
  }

  for (let i = 0; i < activities.length; i++) {
    const act = activities[i]
    const row = {
      [parentIdCol]: parentId, position: i, type: act.type, name: act.name || null,
      duration_minutes: act.duration || null,
      description: act.type === 'checklist' ? (act.notes || null) : (act.description || null),
      coaching_points: act.coachingPoints || null,
      grouping: act.grouping || 'whole', num_groups: act.numGroups || null,
      group_assignments: (Array.isArray(act.groupAssignments) && act.groupAssignments.some(g => g && g.length)) ? act.groupAssignments : null,
      library_activity_id: act.libraryId || null,
      sublocation_id: act.sublocationId || null,
      benchmark_id: act.benchmarkId || null,
      benchmark_version_id: act.benchmarkVersionId || null,
    }
    if (act.type === 'scrimmage') {
      // Config round-trips on both practices and templates; the generated
      // board (roster-specific) is practices-only, gated on teamScoped
      // below.
      row.scrimmage_config = act.scrimmageConfig || null
    }
    if (teamScoped) {
      row.team_staff_id = act.coachId || null; row.helper_name = act.coachId ? null : (act.helperName || null)
      row.tag_snapshot = act.libraryId ? (tagSnapshotByLibraryId[act.libraryId] || null) : null
      row.sublocation_name_snapshot = act.sublocationId ? (subNameById[act.sublocationId] || null) : null
      if (act.type === 'scrimmage') {
        row.scrimmage_rounds = act.scrimmageRounds || null
        // A scrimmage block has no library drill, so its skill tags live in
        // scrimmage_config.skillTagIds. Writing them into tag_snapshot is
        // what makes Goals & Insights attribution work with no SQL change --
        // the attribution helpers already have a
        // `library_activity_id IS NULL AND tag_snapshot IS NOT NULL` branch
        // (20260822000200) that splits a row's minutes across tag_snapshot's
        // categories. Section 8: the block counts toward every area, and is
        // never excluded from the denominator the way breaks/checklists are.
        const stagTags = (act.scrimmageConfig && act.scrimmageConfig.skillTagIds) || []
        row.tag_snapshot = stagTags.length ? stagTags : null
      }
      if (act.type === 'benchmark' && act.benchmarkVersionId) {
        const bmTags = tagsByBenchmarkVersionId[act.benchmarkVersionId] || []
        row.tag_snapshot = bmTags.length ? bmTags : null
      }
    }

    let actId = act.id
    if (isDbId(actId)) {
      const { error } = await supabase.from(activityTable).update(row).eq('id', actId)
      if (error) { console.error('saveActivityTree update activity:', error); errors.push(error); continue }
    } else {
      const { data: created, error } = await supabase.from(activityTable).insert(row).select().single()
      if (error) { console.error('saveActivityTree insert activity:', error); errors.push(error); continue }
      actId = created.id
    }
    keepActIds.add(actId)

    {
      const { error } = await replaceEquipment(equipTable, activityTable === 'practice_activities' ? 'practice_activity_id' : 'template_activity_id', actId, act.equipment)
      if (error) { console.error('saveActivityTree activity equipment:', error); errors.push(error) }
    }

    if (act.type === 'checklist' && itemsTable) {
      const { error } = await replaceChecklistItems(itemsTable, activityTable === 'practice_activities' ? 'practice_activity_id' : 'template_activity_id', actId, act.items)
      if (error) { console.error('saveActivityTree checklist items:', error); errors.push(error) }
    }

    if (act.type === 'station_block' && blockTable) {
      const { data: existingBlock } = await supabase.from(blockTable).select('id').eq(activityTable === 'practice_activities' ? 'practice_activity_id' : 'template_activity_id', actId).maybeSingle()
      const blockRow = {
        rotate: act.rotate !== false,
        station_duration_seconds: (act.stationDuration || 10) * 60,
        transition_duration_seconds: (act.transitionDuration || 2) * 60,
      }
      let blockId = existingBlock && existingBlock.id
      if (blockId) {
        const { error } = await supabase.from(blockTable).update(blockRow).eq('id', blockId)
        if (error) { console.error('saveActivityTree update block:', error); errors.push(error); continue }
      } else {
        blockRow[activityTable === 'practice_activities' ? 'practice_activity_id' : 'template_activity_id'] = actId
        const { data: createdBlock, error } = await supabase.from(blockTable).insert(blockRow).select().single()
        if (error) { console.error('saveActivityTree insert block:', error); errors.push(error); continue }
        blockId = createdBlock.id
      }

      const { data: existingStations } = await supabase.from(stationTable).select('id').eq(blockTable === 'station_blocks' ? 'station_block_id' : 'template_station_block_id', blockId).is('archived_at', null)
      const keepStationIds = new Set()
      const stations = act.stations || []
      for (let si = 0; si < stations.length; si++) {
        const st = stations[si]
        const stRow = {
          [blockTable === 'station_blocks' ? 'station_block_id' : 'template_station_block_id']: blockId,
          position: si, name: st.activityName || st.name || null,
          description: st.description || null,
          coaching_points: st.coachingPoints || null,
          sublocation_id: st.sublocationId || null,
          library_activity_id: st.libraryId || null,
          benchmark_id: st.benchmarkId || null,
          benchmark_version_id: st.benchmarkVersionId || null,
          benchmark_shared_occurrence: !!st.benchmarkSharedOccurrence,
          grouping: st.grouping || 'whole', num_groups: st.numGroups || null,
        }
        if (teamScoped) {
          stRow.team_staff_id = st.coachId || null
          stRow.helper_name = st.coachId ? null : (st.helperName || null)
          stRow.assignments = st.assignments || []
          stRow.group_label = st.groupLabel || null
          stRow.delegated_to = st.delegatedTo || null
          stRow.tag_snapshot = st.libraryId
            ? (tagSnapshotByLibraryId[st.libraryId] || null)
            : (st.benchmarkVersionId ? (tagsByBenchmarkVersionId[st.benchmarkVersionId] || null) : null)
          stRow.sublocation_name_snapshot = st.sublocationId ? (subNameById[st.sublocationId] || null) : null
        }
        let stId = st.id
        if (isDbId(stId)) {
          const { error } = await supabase.from(stationTable).update(stRow).eq('id', stId)
          if (error) { console.error('saveActivityTree update station:', error); errors.push(error); continue }
        } else {
          const { data: createdSt, error } = await supabase.from(stationTable).insert(stRow).select().single()
          if (error) { console.error('saveActivityTree insert station:', error); errors.push(error); continue }
          stId = createdSt.id
        }
        keepStationIds.add(stId)
        {
          const { error } = await replaceEquipment(stationEquipTable, stationTable === 'stations' ? 'station_id' : 'template_station_id', stId, st.equipment)
          if (error) { console.error('saveActivityTree station equipment:', error); errors.push(error) }
        }
      }
      for (const es of existingStations || []) {
        if (!keepStationIds.has(es.id)) await supabase.from(stationTable).update({ archived_at: new Date().toISOString() }).eq('id', es.id)
      }
    }
  }

  for (const ea of existingActs || []) {
    if (!keepActIds.has(ea.id)) await supabase.from(activityTable).update({ archived_at: new Date().toISOString() }).eq('id', ea.id)
  }
  return { errors }
}

// coachId (direct feedback: "the author of a saved practice plan should be
// saved with the practice") is optional so every pre-existing caller that
// hasn't been updated yet still works -- it just won't record an author
// until it is. created_by is set once, only on insert, and never touched
// again; last_edited_by is set on every save (insert or update), so the two
// read identically until a *different* coach saves the same plan.
export async function savePracticeTree(existingId, { teamId, locationId, sublocationId, date, startTime, timezone, scheduledDurationMinutes, prePracticeNotes, activities, coachId }) {
  const row = {
    team_id: teamId, location_id: locationId || null, sublocation_id: sublocationId || null,
    scheduled_at: teamLocalToScheduledAt(date, startTime, timezone), status: date ? 'scheduled' : 'draft',
    scheduled_duration_minutes: scheduledDurationMinutes || null,
    pre_practice_notes: prePracticeNotes === undefined ? null : prePracticeNotes,
  }
  // Copy the location's current name/address in alongside the live FK
  // (Delegated Planning spec: a historical practice must keep showing its
  // location even after the source is archived/deleted -- PracticeDetail's
  // own location lookup already breaks today once a location is archived,
  // since it's filtered out of the non-archived locations list entirely).
  // Only re-stamped while the practice is still being actively saved
  // through this path, which stops once it's run -- exactly the point
  // durability starts to matter.
  if (locationId) {
    const { data: loc } = await supabase.from('locations').select('name,address').eq('id', locationId).maybeSingle()
    if (loc) { row.location_name_snapshot = loc.name; row.location_address_snapshot = loc.address || null }
  } else {
    row.location_name_snapshot = null; row.location_address_snapshot = null
  }
  if (coachId) row.last_edited_by = coachId
  let practiceId = existingId
  if (isDbId(practiceId)) {
    const { error } = await supabase.from('practices').update(row).eq('id', practiceId)
    if (error) { console.error('savePracticeTree:', error); return { error } }
  } else {
    if (coachId) row.created_by = coachId
    const { data, error } = await supabase.from('practices').insert(row).select().single()
    if (error) { console.error('savePracticeTree:', error); return { error } }
    practiceId = data.id
  }
  const { errors } = await saveActivityTree({
    parentIdCol: 'practice_id', parentId: practiceId, activities,
    activityTable: 'practice_activities', equipTable: 'practice_activity_equipment',
    itemsTable: 'practice_activity_checklist_items', blockTable: 'station_blocks',
    stationTable: 'stations', stationEquipTable: 'station_equipment', teamScoped: true,
  })
  if (errors.length) return { data: { id: practiceId }, error: errors[0] }
  return { data: { id: practiceId } }
}
// Tap-to-reassign during a live run: a single-row update to the one
// station, not a full savePracticeTree pass -- that goes through
// saveActivityTree's whole activities/stations/equipment loop, which is
// unnecessary work for changing one field and (more importantly) no
// reason to route through here when nothing about ids, positions, or
// session_groups needs to change. coachId and helperName are mutually
// exclusive -- picking a roster coach clears any freeform helper name and
// vice versa.
export async function updateStationLead(stationId, { coachId, helperName }) {
  const { error } = await supabase.from('stations').update({ team_staff_id: coachId || null, helper_name: coachId ? null : (helperName || null) }).eq('id', stationId)
  if (error) console.error('updateStationLead:', error)
  return { error }
}
// Multi-Coach Builder: the actual concurrency fix (see update_station_content
// migration comment) -- one atomic per-station RPC an assigned coach (or the
// head coach) can call instead of a full savePracticeTree pass, so two
// coaches editing different stations of the same block around the same time
// never clobber each other. Distinct error shapes so the caller can tell
// "this station is gone" (STATION_NOT_FOUND) from "you're not assigned to it
// anymore" (NOT_AUTHORIZED) apart from a generic failure -- both are real,
// expected states per the handoff's own edge-case section, not exceptions.
export async function updateStationContent(practiceId, activityId, stationId, { name, description, coachingPoints, libraryId, sublocationId, grouping, numGroups, equipment }) {
  const { data, error } = await supabase.rpc('update_station_content', {
    p_practice_id: practiceId, p_activity_id: activityId, p_station_id: stationId,
    p_name: name || null, p_description: description || null, p_coaching_points: coachingPoints || null,
    p_library_activity_id: libraryId || null, p_sublocation_id: sublocationId || null,
    p_grouping: grouping || 'whole', p_num_groups: numGroups || null,
    p_equipment_asset_ids: (equipment || []).filter(Boolean),
  })
  if (error) {
    console.error('updateStationContent:', error)
    const msg = error.message || ''
    return { error, notFound: msg.includes('STATION_NOT_FOUND'), notAuthorized: msg.includes('NOT_AUTHORIZED') }
  }
  return { data, error: null }
}
// Same single-row assign as updateStationLead, for a plain (non-station)
// Run of Practice drill -- Practice Setup's per-drill "Unassigned"/coach
// name tap target uses this so a leader can be set for any drill, not just
// stations.
export async function updateActivityLead(practiceActivityId, { coachId, helperName }) {
  const { error } = await supabase.from('practice_activities').update({ team_staff_id: coachId || null, helper_name: coachId ? null : (helperName || null) }).eq('id', practiceActivityId)
  if (error) console.error('updateActivityLead:', error)
  return { error }
}
export async function archivePractice(id) {
  const { error } = await supabase.from('practices').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archivePractice:', error)
  return { error }
}

// ── Recurring schedules ──────────────────────────────────────────────────
export async function createPracticeSeries(teamId, { daysOfWeek, startTime, durationMinutes, locationId, sublocationId, rangeStart, rangeEnd, deselectedDates }) {
  const { data, error } = await supabase.rpc('create_practice_series', {
    p_team_id: teamId, p_days_of_week: daysOfWeek, p_start_time: startTime, p_duration_minutes: durationMinutes,
    p_range_start: rangeStart, p_range_end: rangeEnd, p_location_id: locationId || null, p_sublocation_id: sublocationId || null,
    p_deselected_dates: deselectedDates && deselectedDates.length ? deselectedDates : [],
  })
  if (error) { console.error('createPracticeSeries:', error); return { error } }
  return { data: { seriesId: data.series_id, count: data.count } }
}
// "This only" vs "this and all future" (§6) -- future never touches
// completed occurrences, matching standard calendar-app semantics.
export async function cancelPractice(id, { scope } = {}) {
  if (scope !== 'future') {
    const { error } = await supabase.from('practices').update({ status: 'cancelled' }).eq('id', id)
    if (error) console.error('cancelPractice:', error)
    return { error }
  }
  const { data: p, error: fetchErr } = await supabase.from('practices').select('series_id,scheduled_at').eq('id', id).single()
  if (fetchErr) { console.error('cancelPractice:', fetchErr); return { error: fetchErr } }
  if (!p.series_id) {
    const { error } = await supabase.from('practices').update({ status: 'cancelled' }).eq('id', id)
    if (error) console.error('cancelPractice:', error)
    return { error }
  }
  const { error } = await supabase.from('practices').update({ status: 'cancelled' })
    .eq('series_id', p.series_id).gte('scheduled_at', p.scheduled_at).not('status', 'eq', 'completed')
  if (error) console.error('cancelPractice:', error)
  return { error }
}
export async function restorePractice(id) {
  const { error } = await supabase.from('practices').update({ status: 'scheduled' }).eq('id', id)
  if (error) console.error('restorePractice:', error)
  return { error }
}

// ── Planned absences (§7) -- the coach recording what they were told in
// advance; the historical record of who actually attended lives in
// session_attendance. Persistence into the live run happens by excluding
// these players from AttendanceScreen's default present-set (see
// CommandScreen.jsx) so the normal submitAttendanceSnapshot flow already
// records them absent -- no separate seed/insert, which would race against
// that same snapshot write and get silently overwritten.
export async function fetchPlannedAbsences(practiceIds) {
  if (!practiceIds || !practiceIds.length) return []
  const { data, error } = await supabase.from('planned_absences').select('*').in('practice_id', practiceIds)
  if (error) console.error('fetchPlannedAbsences:', error)
  return data || []
}
// Who said they'd arrive late or leave early, kept apart from planned_absences
// so nothing ever reads "late" as "out". null means this database can't record
// it yet, and the picker then offers only coming and out.
export async function fetchPlannedPartials(practiceIds) {
  if (!practiceIds || !practiceIds.length) return []
  const { data, error } = await supabase.from('planned_partial_attendance').select('practice_id, player_id, kind').in('practice_id', practiceIds)
  if (error) { console.error('fetchPlannedPartials:', error); return null }
  return data || []
}
// changes: [{ practice_id, player_id, status: 'coming'|'late'|'early'|'out' }],
// all saved or none.
export async function setPlannedAttendance(changes) {
  if (!changes.length) return {}
  const { error } = await supabase.rpc('set_planned_attendance', { p_changes: changes })
  if (error) console.error('setPlannedAttendance:', error)
  return { error }
}
// ON CONFLICT DO NOTHING (ignoreDuplicates), not DO UPDATE -- the table
// only grants select/insert/delete to authenticated (no update policy,
// matching the addendum's spec), so a plain upsert would 403.
export async function createPlannedAbsence(practiceId, playerId, notedBy, note) {
  const { error } = await supabase.from('planned_absences').upsert({ practice_id: practiceId, player_id: playerId, noted_by: notedBy, note: note || null }, { onConflict: 'practice_id,player_id', ignoreDuplicates: true })
  if (error) console.error('createPlannedAbsence:', error)
  return { error }
}
export async function deletePlannedAbsence(practiceId, playerId) {
  const { error } = await supabase.from('planned_absences').delete().eq('practice_id', practiceId).eq('player_id', playerId)
  if (error) console.error('deletePlannedAbsence:', error)
  return { error }
}
// ── Notes (§8) -- captured live during a drill/station or at the end of a
// practice. practiceActivityId + stationId (both optional) record what was
// "current" at note-taking time via real ids, not the old blob's fragile
// name-string match. Fetched on demand per practice (history view, note
// counts) rather than bulk-loaded, unlike the old always-in-memory blob.
// Direct feedback: a practice run early/late relative to its scheduled
// time still showed the SCHEDULED date/time in HistoryViewer (Schedule
// Month view / Home's past-practice click) -- the canonical Goals &
// Insights History view already uses the real session's created_at
// (actual start) for this, this brings HistoryViewer in line with it.
// Self-contained (own query, own table) rather than widening
// fetchPracticeRunStatus's shared string-status contract, which several
// unrelated call sites depend on staying a plain "completed"/"started" map.
// setup_confirmed_at (Run Practice tapped) is the real start; created_at is
// when Practice Setup was first opened, which can be well before the run.
export async function fetchPracticeActualStart(practiceId) {
  if (!practiceId) return null
  const { data, error } = await supabase.from('practice_live_sessions').select('created_at,setup_confirmed_at')
    .eq('practice_id', practiceId).eq('status', 'completed')
    .order('created_at', { ascending: false }).limit(1).maybeSingle()
  if (error) { console.error('fetchPracticeActualStart:', error); return null }
  return data ? (data.setup_confirmed_at || data.created_at) : null
}
// Everything the history screens need to draw who was there and for how
// long (attendanceTimeline in constants.js does the math). Pass a sessionId
// (Goals & Insights' history detail is per session) or a practiceId, which
// picks that practice's latest completed run, else its latest aborted one
// that actually started. Returns null when nothing ever ran. The run's end
// falls back to the last attendance row for a session that has no ended_at.
export async function fetchRunAttendance({ practiceId, sessionId }) {
  let q = supabase.from('practice_live_sessions').select('id,status,created_at,setup_confirmed_at,ended_at')
  q = sessionId ? q.eq('id', sessionId) : q.eq('practice_id', practiceId).in('status', ['completed', 'abandoned']).not('setup_confirmed_at', 'is', null)
  const { data: sessions, error } = await q.order('created_at', { ascending: false })
  if (error) { console.error('fetchRunAttendance:', error); return null }
  const run = (sessions || []).find(s => s.status === 'completed') || (sessions || [])[0]
  if (!run) return null
  const { data: rows, error: attErr } = await supabase.from('session_attendance').select('player_id,status,created_at')
    .eq('session_id', run.id).order('created_at', { ascending: true })
  if (attErr) { console.error('fetchRunAttendance:', attErr); return null }
  const runStartMs = new Date(run.setup_confirmed_at || run.created_at).getTime()
  const lastRowMs = (rows || []).reduce((m, r) => Math.max(m, new Date(r.created_at).getTime()), runStartMs)
  const runEndMs = run.ended_at ? new Date(run.ended_at).getTime() : lastRowMs
  return { sessionId: run.id, status: run.status, runStartMs, runEndMs, rows: rows || [] }
}
export async function fetchNotesForPractice(practiceId) {
  if (!practiceId) return []
  const { data, error } = await supabase.from('notes').select('*, note_player_tags(player_id)').eq('practice_id', practiceId).is('archived_at', null).order('created_at', { ascending: true })
  if (error) { console.error('fetchNotesForPractice:', error); return [] }
  return data.map(n => ({ id: n.id, practiceId: n.practice_id, practiceActivityId: n.practice_activity_id, stationId: n.station_id, text: n.text, createdAt: n.created_at, createdBy: n.created_by, authorKind: n.author_kind, authorLabel: n.author_label, playerIds: (n.note_player_tags || []).map(t => t.player_id) }))
}
// Assistant-coach handoff §2.4: playerIds is optional, tagged onto the note
// as a follow-up insert (not an RPC -- staff notes are a plain RLS-gated
// insert like everywhere else in this file; a stray/failed tag insert
// shouldn't roll back a note that otherwise saved fine).
export async function createNote({ practiceId, practiceActivityId, stationId, text, createdBy, playerIds }) {
  const { data, error } = await supabase.from('notes').insert({
    practice_id: practiceId,
    practice_activity_id: practiceActivityId || null,
    station_id: stationId || null,
    text,
    created_by: createdBy,
  }).select().single()
  if (error) { console.error('createNote:', error); return { error } }
  if (playerIds && playerIds.length) {
    const { error: tagErr } = await supabase.from('note_player_tags').insert(playerIds.map(playerId => ({ note_id: data.id, player_id: playerId })))
    if (tagErr) console.error('createNote (player tags):', tagErr)
  }
  return { data }
}
// {drill or station id: {player id: their notes for its skills}} for the
// activity being run (live_session_detail, the same source as the app).
export async function fetchLiveFocus(sessionId) {
  const { data, error } = await supabase.rpc('live_session_detail', { p_session_id: sessionId })
  if (error) { console.error('fetchLiveFocus:', error); return {} }
  return (data && data.focus) || {}
}
export async function archiveNote(id) {
  const { error } = await supabase.from('notes').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveNote:', error)
  return { error }
}
// Reverse-chron player notes via get_player_notes (packaging Phase B):
// on a team whose plan caps history, notes from practices outside the
// visible history are left out and counted in hiddenCount instead (never
// deleted). fetchNotesForPlayer keeps its old array shape for callers that
// do not show the hidden count (the live session's player panel).
export async function fetchPlayerNotes(playerId) {
  const { data, error } = await supabase.rpc('get_player_notes', { p_player_id: playerId })
  if (error) { console.error('fetchPlayerNotes:', error); return { notes: [], hiddenCount: 0 } }
  const notes = ((data && data.notes) || []).map(n => ({ id: n.id, practiceId: n.practice_id, practiceActivityId: n.practice_activity_id, stationId: n.station_id, text: n.text, authorKind: n.author_kind, authorLabel: n.author_label, createdBy: n.created_by, createdAt: n.created_at }))
  return { notes, hiddenCount: (data && data.hidden_count) || 0 }
}
export async function fetchNotesForPlayer(playerId) {
  return (await fetchPlayerNotes(playerId)).notes
}

export async function fetchTemplatesFull() {
  const [tplsRes, actsRes, equipRes, itemsRes, blocksRes, stationsRes, stationEquipRes] = await Promise.all([
    supabase.from('templates').select('*').is('archived_at', null),
    supabase.from('template_activities').select('*').is('archived_at', null),
    supabase.from('template_activity_equipment').select('*'),
    supabase.from('template_activity_checklist_items').select('*').order('position'),
    supabase.from('template_station_blocks').select('*'),
    supabase.from('template_stations').select('*').is('archived_at', null).order('position'),
    supabase.from('template_station_equipment').select('*'),
  ])
  if (tplsRes.error) { console.error('fetchTemplatesFull:', tplsRes.error); throw tplsRes.error }
  const equipByAct = {}
  for (const e of equipRes.data || []) (equipByAct[e.template_activity_id] ||= []).push(e.asset_id)
  const itemsByAct = {}
  for (const it of itemsRes.data || []) (itemsByAct[it.template_activity_id] ||= []).push(it)
  const blocksByAct = {}
  for (const b of blocksRes.data || []) (blocksByAct[b.template_activity_id] ||= []).push(b)
  const stationsByBlock = {}
  for (const s of stationsRes.data || []) (stationsByBlock[s.template_station_block_id] ||= []).push(s)
  const stationEquipByStation = {}
  for (const se of stationEquipRes.data || []) (stationEquipByStation[se.template_station_id] ||= []).push(se.asset_id)

  const actsByTpl = {}
  for (const a of (actsRes.data || []).sort((x, y) => x.position - y.position)) (actsByTpl[a.template_id] ||= []).push(a)

  return (tplsRes.data || []).map(t => {
    const activities = (actsByTpl[t.id] || []).map(a => mapActivityRow(a, equipByAct, itemsByAct, blocksByAct, stationsByBlock, stationEquipByStation))
    return {
      id: t.id, name: t.name, sport: t.sport, locationId: t.location_id || '',
      organizationId: t.organization_id, ownerUserId: t.owner_user_id, sharedWithOrganizationId: t.shared_with_organization_id,
      createdAt: t.created_at, updatedAt: t.updated_at, defaultTeamId: t.default_team_id || '',
      prePracticeNotes: t.pre_practice_notes ?? null,
      durMin: sumMinsLocal(activities), activities,
    }
  })
}
export async function saveTemplateTree(ownerUserId, existingId, { name, sport, locationId, teamId, prePracticeNotes, activities, sourcePracticeId }) {
  const row = { name, sport: sport || 'General', location_id: locationId || null, default_team_id: teamId || null }
  // Left out, not nulled, when a caller doesn't pass it: saving must never
  // wipe a warmup the screen didn't show.
  if (prePracticeNotes !== undefined) row.pre_practice_notes = prePracticeNotes
  // Save as Template is head-coach-only when it's converting a real
  // historical team practice (Delegated Planning spec Section 6) --
  // source_practice_id is the lineage pointer templates_insert_manage's
  // RLS actually checks can_manage_team against. Only ever set by the two
  // "Save as Template from History" call sites; Library's own from-scratch
  // Create Template flow and Builder's unsaved-draft-to-template flow both
  // leave it null, since neither has (or needs) an existing practices row.
  if (sourcePracticeId) row.source_practice_id = sourcePracticeId
  let tplId = existingId
  if (isDbId(tplId)) {
    const { error } = await supabase.from('templates').update(row).eq('id', tplId)
    if (error) { console.error('saveTemplateTree:', error); return { error } }
  } else {
    const { data, error } = await supabase.from('templates').insert(Object.assign({ owner_user_id: ownerUserId }, row)).select().single()
    if (error) { console.error('saveTemplateTree:', error); return { error } }
    tplId = data.id
  }
  const { errors } = await saveActivityTree({
    parentIdCol: 'template_id', parentId: tplId, activities,
    activityTable: 'template_activities', equipTable: 'template_activity_equipment',
    itemsTable: 'template_activity_checklist_items', blockTable: 'template_station_blocks',
    stationTable: 'template_stations', stationEquipTable: 'template_station_equipment', teamScoped: false,
  })
  if (errors.length) return { data: { id: tplId }, error: errors[0] }
  return { data: { id: tplId } }
}
export async function archiveTemplate(id) {
  const { error } = await supabase.from('templates').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveTemplate:', error)
  return { error }
}

// ── Live sessions (practice_live_sessions + append-only history tables) ────────
// Persistence model: current_phase_started_at/paused_at/total_paused_seconds
// drive the timer -- elapsed is always derived client-side from these three
// timestamps, never written per-tick. Every control-affecting write is
// optimistic-concurrency gated (WHERE id=? AND version=?); RLS additionally
// enforces controller_user_id=auth.uid() on update, so a stale/non-controller
// write fails structurally, not just by convention. attendance/groups are
// append-only inserts (current = latest batch by created_at), matching the
// schema's own history-table pattern.

export async function findActiveLiveSession(practiceId) {
  const { data, error } = await supabase.from('practice_live_sessions').select('*')
    .eq('practice_id', practiceId).eq('status', 'active')
    .order('created_at', { ascending: false }).limit(1).maybeSingle()
  if (error) { console.error('findActiveLiveSession:', error); return null }
  return data
}

// Home's top join bar (direct feedback): every other "is something live"
// check in this app is scoped to one specific practice_id the caller
// already has in hand (isSessionLive on a hero/detail card, the bottom
// live-resume bar's own liveId) -- none of them can answer "is ANYTHING
// live across any of my teams right now," which is exactly what a coach
// who hasn't personally opened/started this practice needs (an assistant
// whose head coach just went live, or the same coach checking a second
// team). No team filter needed server-side -- practice_live_sessions_
// select_access already scopes results to whichever practices this caller
// can access at all, the same trust model team_invites_select/
// org_invites_select already lean on elsewhere in this schema.
// Excludes archived teams and anything older than STALE_LIVE_SESSION_MS --
// direct feedback: a month-old, never-actually-started dev-test session
// (its team long since archived) still had status='active' and got
// surfaced here as a real joinable practice with nothing in it. Nothing
// in this app has ever transitioned a session out of 'active' except an
// explicit end/abort by a coach, so an abandoned browser tab leaves the
// row live forever otherwise. Six hours is comfortably longer than any
// real practice + wrap-up. Doesn't delete or archive the row -- just
// stops surfacing it as live/joinable.
//
// Also opportunistically triggers the real server-side cleanup
// (abandon_stale_live_sessions, 20260810030000_auto_abandon_stale_sessions.sql)
// before reading -- this client-side filter alone only ever hid a stale row
// from this one banner, the underlying row stayed status='active' forever,
// so every *other* "is this live" check in the app (findActiveLiveSession,
// PreviewView's routing) would still treat it as real. The RPC is cheap and
// idempotent (a targeted UPDATE gated on the same staleness rule, almost
// always zero rows), so firing it on every 20s poll this function already
// gets is fine -- no dedicated scheduled-job infra exists in this project,
// this is the lazy "whoever's on Home eventually triggers it" pattern
// BUILD-STATUS's own Known Gaps entry proposed instead. Errors are
// swallowed, not surfaced -- a failed cleanup attempt just means this
// banner's own client-side filter (unaffected) keeps doing its job until
// the next poll tries again.
const STALE_LIVE_SESSION_MS = 6 * 60 * 60 * 1000
export async function fetchActiveLiveSessions() {
  await supabase.rpc('abandon_stale_live_sessions').then(({ error }) => {
    if (error) console.error('abandon_stale_live_sessions:', error)
  })
  const staleCutoff = new Date(Date.now() - STALE_LIVE_SESSION_MS).toISOString()
  const { data, error } = await supabase.from('practice_live_sessions')
    .select('id, practice_id, controller_user_id, setup_confirmed_at, created_at, practices(team_id, teams(archived_at))')
    .eq('status', 'active').gte('created_at', staleCutoff)
  if (error) { console.error('fetchActiveLiveSessions:', error); return [] }
  return (data || []).filter(r => r.practices && !r.practices.teams?.archived_at).map(r => ({
    sessionId: r.id, practiceId: r.practice_id, teamId: r.practices.team_id,
    controllerUserId: r.controller_user_id, setupConfirmedAt: r.setup_confirmed_at,
  }))
}

// Atomic create-or-join (20260805040000_start_or_join_live_session.sql) --
// replaces the old find-then-maybe-create pattern everywhere a coach can
// reach a practice that might already be live for someone else (Run Now /
// Join Practice / the mount effect below). Returns null on a real failure
// (network/auth); { session, created } otherwise -- created tells the
// caller whether this is a brand-new session (needs the one-time station
// seed + preview-link) or one they're joining already in progress.
export async function startOrJoinLiveSession(practiceId) {
  const { data, error } = await supabase.rpc('start_or_join_live_session', { p_practice_id: practiceId })
  if (error) { console.error('startOrJoinLiveSession:', error); return null }
  return { session: data.session, created: data.created }
}

// A genuine network failure (offline, request never reached the server)
// looks identical to a stale-version conflict at the call site otherwise
// (both resolve with data:null) -- but they need opposite handling. A
// conflict means someone else moved the session forward, so refetching is
// correct. A network failure means nothing changed server-side, so
// refetching (which will also fail offline) and blowing away local state
// would blank the coach's screen mid-practice over a momentary signal drop.
// Real Postgrest/PG errors always carry a `code`; a fetch-level failure
// doesn't.
function isNetworkError(error) {
  if (!error) return false
  if (error.code) return false
  const msg = (error.message || '').toLowerCase()
  return msg.includes('fetch') || msg.includes('network') || msg.includes('load failed') || (typeof navigator !== 'undefined' && navigator.onLine === false)
}

// A single present/absent tap during Practice Setup, real-coach-to-
// real-coach concurrency-safe: one atomic add/remove on the server (see
// toggle_setup_presence, 20260813163000), not a version-checked read-
// modify-write -- two different coaches toggling two different players at
// the same moment can never clobber each other this way, unlike routing
// this through updateLiveSession's normal optimistic-concurrency path
// would. Returns the updated row directly (or null on error/offline); the
// caller applies it straight to local session state, same as any other
// direct session-mutating RPC (takeControl, etc).
export async function toggleSetupPresence(sessionId, kind, targetId) {
  const { data, error } = await supabase.rpc('toggle_setup_presence', { p_session_id: sessionId, p_kind: kind, p_target_id: targetId })
  if (error) { console.error('toggleSetupPresence:', error); return null }
  return data
}

// Returns { data, offline }. data is the updated row, or null if the
// version was stale (someone else wrote first / took control) or the
// request never reached the server. offline distinguishes the two --
// caller should only refetch-and-reconcile when offline is false.
export async function updateLiveSession(id, version, patch) {
  try {
    const { data, error } = await supabase.from('practice_live_sessions')
      .update(Object.assign({}, patch, { version: version + 1 }))
      .eq('id', id).eq('version', version).select().maybeSingle()
    if (error) {
      if (!isNetworkError(error)) console.error('updateLiveSession:', error)
      return { data: null, offline: isNetworkError(error) }
    }
    return { data, offline: false }
  } catch (e) {
    return { data: null, offline: true }
  }
}

// Every live control action (advance, go_back, jump_to, start_block,
// toggle_play, nudge, end, auto_advance) goes through this one RPC, shared
// with the iOS app and Apple Watch -- see 20261102000000_live_session_command.sql.
// The server applies the same rules for every client, keeps the activity log
// in step, and treats a re-sent operationId as already done. Returns
// { status, data, offline }: status is ok | stale | duplicate | noop |
// not_due, and data is the current session row whatever the status, so a
// conflict needs no separate refetch. data is null only when offline or on
// an outright error (not allowed, unknown activity).
export async function liveSessionCommand(id, version, operationId, command, args = {}) {
  try {
    const { data, error } = await supabase.rpc('live_session_command', {
      p_session_id: id, p_expected_version: version, p_operation_id: operationId, p_command: command, p_args: args,
    })
    if (error) {
      if (!isNetworkError(error)) console.error('liveSessionCommand:', error)
      return { status: null, data: null, offline: isNetworkError(error) }
    }
    return { status: data.status, data: data.session, offline: false }
  } catch (e) {
    return { status: null, data: null, offline: true }
  }
}

export async function takeControl(id, version, userId) {
  return updateLiveSession(id, version, { controller_user_id: userId })
}

// onStatusChange (optional) reports the channel's own connection state
// ('SUBSCRIBED'/'CHANNEL_ERROR'/'TIMED_OUT'/'CLOSED') -- postgres_changes
// has no catch-up/replay, so any UPDATE that happens while the socket is
// disconnected (a dropped venue wifi/cellular connection, common on a
// field with spotty service) is simply never delivered once it reconnects.
// Callers should treat every 'SUBSCRIBED' after the first as "we may have
// missed something" and force a fresh fetch, not just trust the next
// payload that happens to arrive.
export function subscribeToLiveSession(id, onUpdate, onStatusChange) {
  const channel = supabase.channel('live_session_' + id)
    .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'practice_live_sessions', filter: 'id=eq.' + id }, payload => onUpdate(payload.new))
  channel.subscribe(status => { if (onStatusChange) onStatusChange(status) })
  return channel
}

// "Who has this practice open" presence -- pure Realtime Presence, no
// table and no RLS involved (it's ephemeral client-to-client state over
// the same websocket infra subscribeToLiveSession already uses, not a DB
// write). Keyed by practice_id rather than live_session_id so a coach
// still on the Practice Setup screen and a helper who already opened the
// live link show up together, and so PreviewView/CommandScreen/HelperView
// all land on the same channel for the same practice regardless of which
// stage each viewer is in. Each client tracks {kind:'coach', label} or
// {kind:'anon'}; onChange gets the merged {coachNames, anonCount} every
// time anyone joins or leaves. Returns an unsubscribe function.
export function subscribeToPracticePresence(practiceId, me, onChange) {
  const channel = supabase.channel('practice_presence_' + practiceId, {
    config: { presence: { key: (typeof crypto !== 'undefined' && crypto.randomUUID) ? crypto.randomUUID() : String(Math.random()) } }
  })
  channel.on('presence', { event: 'sync' }, () => {
    const raw = channel.presenceState()
    const coachNames = new Set()
    let anonCount = 0
    Object.values(raw).forEach(entries => entries.forEach(e => {
      if (e.kind === 'coach' && e.label) coachNames.add(e.label)
      else if (e.kind === 'anon') anonCount++
    }))
    onChange({ coachNames: [...coachNames], anonCount })
  })
  channel.subscribe(status => { if (status === 'SUBSCRIBED') channel.track(me) })
  return () => { supabase.removeChannel(channel) }
}

// Multi-Coach Builder: "Coach X is editing Station Y" -- same Supabase
// Realtime Presence mechanism as subscribeToPracticePresence above (no new
// table, ephemeral client-to-client state), but keyed per-station rather
// than per-practice so the head coach's skeleton view can tell which
// specific station a coach currently has open, not just that someone,
// somewhere in the practice, does. A separate function/channel rather than
// extending subscribeToPracticePresence's own aggregation (which already
// has three working call sites -- PreviewView/CommandScreen/HelperView --
// flattening every tracked entry into one coachNames set with no per-
// station grouping) so this doesn't risk changing what those already do.
export function subscribeToStationPresence(stationId, me, onChange) {
  const channel = supabase.channel('station_presence_' + stationId, {
    config: { presence: { key: (typeof crypto !== 'undefined' && crypto.randomUUID) ? crypto.randomUUID() : String(Math.random()) } }
  })
  channel.on('presence', { event: 'sync' }, () => {
    const raw = channel.presenceState()
    const coachNames = new Set()
    Object.values(raw).forEach(entries => entries.forEach(e => { if (e.kind === 'coach' && e.label) coachNames.add(e.label) }))
    onChange([...coachNames])
  })
  channel.subscribe(status => { if (status === 'SUBSCRIBED' && me) channel.track(me) })
  return () => { supabase.removeChannel(channel) }
}

// Best-effort audit log of control actions. Not yet wired to client-side
// retry/offline-queue logic (that's stage 7) so duplicate suppression only
// helps against double-submits within this session, not resumed retries.
export async function submitOperation(sessionId, submittedBy, actionType) {
  const { error } = await supabase.from('session_operations')
    .insert({ session_id: sessionId, operation_id: crypto.randomUUID(), submitted_by: submittedBy, action_type: actionType })
  if (error && error.code !== '23505') console.error('submitOperation:', error)
}

export async function submitAttendanceSnapshot(sessionId, markedBy, presentIds, allPlayerIds) {
  const rows = allPlayerIds.map(id => ({ session_id: sessionId, player_id: id, status: presentIds.has(id) ? 'present' : 'absent', marked_by: markedBy }))
  if (!rows.length) return
  const { error } = await supabase.from('session_attendance').insert(rows)
  if (error) console.error('submitAttendanceSnapshot:', error)
}

export async function fetchLatestAttendance(sessionId) {
  const { data, error } = await supabase.from('session_attendance').select('player_id,status,created_at')
    .eq('session_id', sessionId).order('created_at', { ascending: false })
  if (error) { console.error('fetchLatestAttendance:', error); return {} }
  const seen = {}
  for (const row of data || []) if (!(row.player_id in seen)) seen[row.player_id] = row.status
  return seen
}

// groups: array of arrays of player ids, index = group_number - 1. Used both
// for regular-activity sub-grouping and for station-block per-station
// assignment (group_number i = whoever starts at station i).
// stationId is optional -- block-level "who's at which station" groups pass
// none (station_id stays null); a station's own internal partners/groups
// split passes its station id, keeping the two kinds of grouping distinct
// under the same (session, activity) key. roundNumber only matters (and
// only gets stored) alongside a stationId -- a station's occupants change
// every rotation round, so "the latest split for this station" has to be
// scoped to a specific round or it'd resolve to a stale prior round's pairs.
export async function saveSessionGroups(sessionId, practiceActivityId, createdBy, groups, stationId, roundNumber) {
  const rows = groups.map((g, i) => ({ session_id: sessionId, practice_activity_id: practiceActivityId, station_id: stationId || null, round_number: stationId ? (roundNumber ?? 0) : null, group_number: i + 1, created_by: createdBy }))
  if (!rows.length) return
  const { data: groupRows, error } = await supabase.from('session_groups').insert(rows).select()
  if (error) { console.error('saveSessionGroups:', error); return }
  // group_number, not array position -- .insert(rows).select() doesn't
  // guarantee the returned rows come back in the same order they were
  // sent, so zipping by index risked pairing a group's row with a
  // different group's player list whenever the response order didn't
  // match the request order.
  const memberRows = []
  groupRows.forEach(gr => { (groups[gr.group_number - 1] || []).forEach(pid => memberRows.push({ group_id: gr.id, player_id: pid })) })
  if (memberRows.length) {
    const { error: mErr } = await supabase.from('session_group_members').insert(memberRows)
    if (mErr) console.error('saveSessionGroups members:', mErr)
  }
}

// Wrapped in try/catch (unlike most reads in this file) because this one
// feeds a live-session render effect that has no other error handling of
// its own -- on flaky venue wifi a genuine network failure here can throw
// rather than resolve to a clean Postgrest {error}, and an unhandled
// rejection inside that effect's async IIFE silently leaves the station
// groups (and therefore the "Up Next"/rotation view built from them) blank
// with nothing to ever retry it. Same null-on-failure contract either way.
export async function fetchLatestGroups(sessionId, practiceActivityId, stationId, roundNumber) {
  try {
    let q = supabase.from('session_groups').select('*').eq('session_id', sessionId).eq('practice_activity_id', practiceActivityId)
    q = stationId ? q.eq('station_id', stationId).eq('round_number', roundNumber ?? 0) : q.is('station_id', null)
    const { data: groups, error } = await q.order('created_at', { ascending: false })
    if (error) { console.error('fetchLatestGroups:', error); return null }
    if (!groups || !groups.length) return null
    const latestTime = groups[0].created_at
    const latestGroups = groups.filter(g => g.created_at === latestTime).sort((a, b) => a.group_number - b.group_number)
    const { data: members } = await supabase.from('session_group_members').select('group_id,player_id').in('group_id', latestGroups.map(g => g.id))
    return latestGroups.map(g => (members || []).filter(m => m.group_id === g.id).map(m => m.player_id))
  } catch (e) {
    console.error('fetchLatestGroups:', e)
    return null
  }
}

// Scrimmage board override, session-scoped (ROP-Scrimmage-Handoff.md §5.2).
// Same append-only lifecycle as session_groups: every Repair / Regenerate /
// manual edit / live pick-up-and-drop inserts a fresh snapshot rather than
// updating one, and "current" = the newest row for that (session, activity).
// `rounds` is the same shape as practice_activities.scrimmage_rounds.
export async function saveSessionScrimmageBoard(sessionId, practiceActivityId, createdBy, rounds) {
  const { error } = await supabase.from('session_scrimmage_boards').insert({
    live_session_id: sessionId, practice_activity_id: practiceActivityId,
    rounds: rounds || [], created_by: createdBy,
  })
  if (error) { console.error('saveSessionScrimmageBoard:', error); return { error } }
  return {}
}

// Sibling of fetchLatestGroups: hardened against a hard network throw (feeds
// a live-session render path with no error handling of its own) and given a
// bounded 3-attempt retry, since a transient failure here would otherwise
// silently drop the live board back to the plan for the rest of the mount.
// Returns the latest rounds array, or null if there is no session override
// (caller then falls back to the plan's scrimmage_rounds).
export async function fetchLatestScrimmageBoard(sessionId, practiceActivityId) {
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      const { data, error } = await supabase.from('session_scrimmage_boards')
        .select('rounds,created_at')
        .eq('live_session_id', sessionId).eq('practice_activity_id', practiceActivityId)
        .order('created_at', { ascending: false }).limit(1).maybeSingle()
      if (error) { console.error('fetchLatestScrimmageBoard:', error); }
      else return data ? (data.rounds || null) : null
    } catch (e) {
      console.error('fetchLatestScrimmageBoard:', e)
    }
    await new Promise(r => setTimeout(r, 250 * (attempt + 1)))
  }
  return null
}

// Reconstructs the in-memory "currently open log row" ref after a resume
// (page reload, new device) -- the ref itself doesn't survive a remount.
export async function findOpenActivityLogId(sessionId) {
  const { data, error } = await supabase.from('session_activity_log').select('id')
    .eq('session_id', sessionId).is('ended_at', null).order('started_at', { ascending: false }).limit(1).maybeSingle()
  if (error) { console.error('findOpenActivityLogId:', error); return null }
  return data ? data.id : null
}

export async function openActivityLog(sessionId, loggedBy, { practiceActivityId, stationId }, presentPlayerIds) {
  const { data, error } = await supabase.from('session_activity_log').insert({
    session_id: sessionId, practice_activity_id: practiceActivityId || null, station_id: stationId || null,
    started_at: new Date().toISOString(), present_player_ids: presentPlayerIds || [], logged_by: loggedBy,
  }).select().single()
  if (error) { console.error('openActivityLog:', error); return null }
  return data.id
}

export async function closeActivityLog(logId) {
  if (!logId) return
  const { error } = await supabase.from('session_activity_log').update({ ended_at: new Date().toISOString() }).eq('id', logId)
  if (error) console.error('closeActivityLog:', error)
}

// Discards a log row instead of closing it -- used when a jump-navigation
// (Overview list) passed through an activity for under MIN_LOG_MS, so a
// glance while browsing doesn't leave a permanent zero-duration entry in
// Planned vs. Actual.
export async function deleteActivityLog(logId) {
  if (!logId) return
  const { error } = await supabase.from('session_activity_log').delete().eq('id', logId)
  if (error) console.error('deleteActivityLog:', error)
}

// expires_at is NOT NULL with no default -- 24h covers same-day overrun
// without leaving a share link valid indefinitely. scope: 'helper_read'
// (follow-along, default) or 'helper_attendance' (also lets the link mark
// players present/absent via submit_helper_attendance).
export async function createHelperShareToken(liveSessionId, createdBy, scope) {
  const { data, error } = await supabase.from('session_access_tokens')
    .insert({ live_session_id: liveSessionId, scope: scope || 'helper_read', created_by: createdBy, expires_at: new Date(Date.now() + 24 * 3600 * 1000).toISOString() })
    .select().single()
  if (error) { console.error('createHelperShareToken:', error); return null }
  return data.id
}

// ── Anon-facing views (coach-authenticated half) ────────────────────────────
// Everything an anonymous helper/preview viewer sees goes through three
// security-definer RPCs (get_preview_view/get_live_session_view/
// submit_helper_attendance) -- deliberately not direct table reads, since
// anon has zero table grants. These wrappers are the coach-authenticated
// side: creating/reusing the preview_sessions + session_access_tokens rows
// those RPCs read from.

// Reuses an existing, not-yet-live preview session for this practice
// (matching the old "don't regenerate the link every time" UX), and reuses
// a still-valid preview-scope token for it rather than minting a new one
// on every Share tap.
export async function findOrCreatePreviewToken(practiceId, createdBy) {
  let { data: existing } = await supabase.from('preview_sessions').select('id')
    .eq('practice_id', practiceId).is('live_session_id', null)
    .order('created_at', { ascending: false }).limit(1).maybeSingle()
  let previewSessionId = existing ? existing.id : null
  if (!previewSessionId) {
    const { data: created, error } = await supabase.from('preview_sessions').insert({ practice_id: practiceId }).select().single()
    if (error) { console.error('findOrCreatePreviewToken:', error); return null }
    previewSessionId = created.id
  }
  const { data: existingToken } = await supabase.from('session_access_tokens').select('id')
    .eq('preview_session_id', previewSessionId).eq('scope', 'preview').is('revoked_at', null)
    .gt('expires_at', new Date().toISOString()).order('created_at', { ascending: false }).limit(1).maybeSingle()
  if (existingToken) return existingToken.id
  const { data: token, error: tErr } = await supabase.from('session_access_tokens')
    .insert({ preview_session_id: previewSessionId, scope: 'preview', created_by: createdBy, expires_at: new Date(Date.now() + 7 * 24 * 3600 * 1000).toISOString() })
    .select().single()
  if (tErr) { console.error('findOrCreatePreviewToken token:', tErr); return null }
  return token.id
}

// Links a not-yet-live preview session (if one exists for this practice) to
// the live session just created, and mints the helper_read token the
// preview viewer needs to redirect -- see migration
// 20260707220000_preview_view_live_handoff.sql.
export async function linkPreviewToLiveSession(practiceId, liveSessionId) {
  const { error } = await supabase.rpc('link_preview_to_live_session', { p_practice_id: practiceId, p_live_session_id: liveSessionId })
  if (error) console.error('linkPreviewToLiveSession:', error)
}

export async function getPreviewByToken(token) {
  const { data, error } = await supabase.rpc('get_preview_view', { p_token: token })
  if (error) { console.error('getPreviewByToken:', error); return { error: 'request_failed' } }
  return data
}

export async function getLiveSessionByToken(token) {
  const { data, error } = await supabase.rpc('get_live_session_view', { p_token: token })
  if (error) { console.error('getLiveSessionByToken:', error); return { error: 'request_failed' } }
  return data
}

export async function submitHelperAttendanceByToken(token, playerId, status) {
  const { data, error } = await supabase.rpc('submit_helper_attendance', { p_token: token, p_player_id: playerId, p_status: status })
  if (error) { console.error('submitHelperAttendanceByToken:', error); return { error: 'request_failed' } }
  return data
}

// Anonymous helper note submission (Assistant Coach handoff §0.2/§2) -- a
// first for this app, so it's the one write RPC among the notes functions
// above (which are all plain RLS-gated inserts for signed-in staff);
// everything else here reuses the same `notes`/`note_player_tags` tables.
export async function submitPracticeNoteByToken(token, body, practiceActivityId, stationId, authorLabel, playerIds) {
  const { data, error } = await supabase.rpc('submit_practice_note_by_token', { p_token: token, p_body: body, p_practice_activity_id: practiceActivityId || null, p_station_id: stationId || null, p_author_label: authorLabel || null, p_player_ids: playerIds || [] })
  if (error) { console.error('submitPracticeNoteByToken:', error); return { error: 'request_failed' } }
  return data
}

export async function submitFeedback(userId, { contactEmail, message, pageContext }) {
  const { error } = await supabase.from('feedback').insert({ user_id: userId, contact_email: contactEmail || null, message, page_context: pageContext || null })
  if (error) console.error('submitFeedback:', error)
  return { error }
}

export async function submitPublicFeedback({ email, message, pageContext }) {
  const { data, error } = await supabase.rpc('submit_public_feedback', { p_email: email, p_message: message, p_page_context: pageContext || null })
  if (error) { console.error('submitPublicFeedback:', error); return { error: 'request_failed' } }
  return data
}

// ── Team goals (ROP-Goals-TeamNav-Handoff.md) ─────────────────────────────────

export async function fetchTeamGoals(teamId) {
  const { data, error } = await supabase.from('team_goals').select('*').eq('team_id', teamId).is('archived_at', null)
  if (error) { console.error('fetchTeamGoals:', error); return [] }
  return (data || []).map(g => ({ id: g.id, teamId: g.team_id, categoryId: g.skill_category_id, targetPct: Number(g.target_pct) }))
}
// Slider-per-category editor (2026-07-19, category-level not tag-level --
// team_goals.skill_category_id, not skill_tag_id): one atomic replace
// instead of N separate row writes. Server-side re-validates the sum
// (0 or 100) so a stale client can't slip a partial save through.
export async function setTeamGoals(teamId, targets) {
  const { error } = await supabase.rpc('set_team_goals', {
    p_team_id: teamId,
    p_targets: targets.map(t => ({ skill_category_id: t.categoryId, target_pct: t.targetPct })),
  })
  if (error) console.error('setTeamGoals:', error)
  return { error }
}
export async function updateGoalsWindowWeeks(teamId, weeks) {
  const { error } = await supabase.from('teams').update({ goals_window_weeks: weeks }).eq('id', teamId)
  if (error) console.error('updateGoalsWindowWeeks:', error)
  return { error }
}
export async function fetchTeamGoalReport(teamId) {
  const { data, error } = await supabase.rpc('get_team_goal_report', { p_team_id: teamId })
  // Resolving to null on error was indistinguishable from the `useState(null)`
  // GoalsScreen starts with, so an RPC failure left the screen stuck on its
  // "Loading..." gate forever instead of rendering. {} matches how
  // fetchTeamGoals/fetchTeamSessionHistory already degrade to an empty-but-
  // truthy value on error.
  if (error) { console.error('fetchTeamGoalReport:', error); return {} }
  return data
}
// Enhancement 1, Skill-Development Trends. One batch RPC for every
// configured goal category's weekly Planned/Actual/Target -- see
// get_team_goal_trends in
// supabase/migrations/20260802010000_get_team_goal_trends.sql for the
// server-side attribution rules (team-timezone Monday-Sunday buckets,
// Planned computed from each completed session's own saved plan rather
// than get_team_goal_report's forward-looking "planned" bucket).
// Development Pulse focus-team selection, priority 2 (no upcoming
// practice -> most recently active visible team). One batch call across
// every candidate team id -- see get_teams_recent_completed_session in
// supabase/migrations/20260804010000_teams_recent_completed_session.sql --
// never a per-team query from Home.
export async function fetchTeamsRecentCompletedSession(teamIds) {
  if (!teamIds || !teamIds.length) return []
  const { data, error } = await supabase.rpc('get_teams_recent_completed_session', { p_team_ids: teamIds })
  if (error) { console.error('fetchTeamsRecentCompletedSession:', error); return [] }
  return (data || []).map(r => ({ teamId: r.team_id, lastCompletedAt: r.last_completed_at }))
}
// Home's "you have notes to review" nudge (direct feedback) -- one batch
// call across every visible team rather than one get_team_session_history
// per team just to check has_unviewed_notes.
export async function fetchTeamsWithUnviewedNotes(teamIds) {
  if (!teamIds || !teamIds.length) return []
  const { data, error } = await supabase.rpc('get_teams_with_unviewed_notes', { p_team_ids: teamIds })
  if (error) { console.error('fetchTeamsWithUnviewedNotes:', error); return [] }
  return data || []
}
// "Ignore" on that nudge: marks the team's waiting notes viewed in one go.
// A note added later prompts again.
export async function ignoreTeamPracticeNotes(teamId) {
  const { error } = await supabase.rpc('ignore_team_practice_notes', { p_team_id: teamId })
  if (error) console.error('ignoreTeamPracticeNotes:', error)
  return { error }
}
export async function fetchTeamGoalTrends(teamId, windowWeeks) {
  const { data, error } = await supabase.rpc('get_team_goal_trends', { p_team_id: teamId, p_window_weeks: windowWeeks || null })
  if (error) { console.error('fetchTeamGoalTrends:', error); return null }
  return data
}
export async function fetchTeamSessionHistory(teamId) {
  const { data, error } = await supabase.rpc('get_team_session_history', { p_team_id: teamId })
  if (error) { console.error('fetchTeamSessionHistory:', error); return [] }
  return data || []
}
// Practice History's unreviewed-note dot: marking viewed is a plain update
// against notes.viewed_at, covered by the same notes_update_archive RLS
// policy (can_access_practice) archiveNote already relies on -- no RPC
// needed for either the single-practice or whole-team-at-once case.
export async function markPracticeNotesViewed(practiceId) {
  const { error } = await supabase.from('notes').update({ viewed_at: new Date().toISOString() }).eq('practice_id', practiceId).is('viewed_at', null).is('archived_at', null)
  if (error) console.error('markPracticeNotesViewed:', error)
  return { error }
}
export async function markNotesViewedForPractices(practiceIds) {
  if (!practiceIds || !practiceIds.length) return { error: null }
  const { error } = await supabase.from('notes').update({ viewed_at: new Date().toISOString() }).in('practice_id', practiceIds).is('viewed_at', null).is('archived_at', null)
  if (error) console.error('markNotesViewedForPractices:', error)
  return { error }
}
export async function setSessionExclusion(sessionId, excluded) {
  const { error } = await supabase.rpc('set_session_exclusion', { p_session_id: sessionId, p_excluded: excluded })
  if (error) console.error('setSessionExclusion:', error)
  return { error }
}
export async function adjustSessionActivity(logId, startedAt, endedAt) {
  const { error } = await supabase.rpc('adjust_session_activity', { p_log_id: logId, p_started_at: startedAt, p_ended_at: endedAt })
  if (error) console.error('adjustSessionActivity:', error)
  return { error }
}
export async function addSessionActivityRow(sessionId, { practiceActivityId, stationId, startedAt, endedAt }) {
  const { data, error } = await supabase.rpc('add_session_activity_row', {
    p_session_id: sessionId, p_practice_activity_id: practiceActivityId || null, p_station_id: stationId || null,
    p_started_at: startedAt, p_ended_at: endedAt,
  })
  if (error) { console.error('addSessionActivityRow:', error); return { error } }
  return { data: { id: data } }
}
// Enhancement 5, Practice Execution Scorecard. Structured measures for one
// completed session -- see get_session_execution_scorecard in
// supabase/migrations/20260802030000_get_session_execution_scorecard.sql.
export async function fetchSessionExecutionScorecard(sessionId) {
  const { data, error } = await supabase.rpc('get_session_execution_scorecard', { p_session_id: sessionId })
  if (error) { console.error('fetchSessionExecutionScorecard:', error); return null }
  return data
}
// Real elapsed timing for one completed session's activities, for the
// planned-vs-actual History detail (handoff §5.3) -- this is the first
// frontend read path for session_activity_log's timing columns.
export async function fetchSessionActivityLog(sessionId) {
  const { data, error } = await supabase.from('session_activity_log').select('*').eq('session_id', sessionId).order('started_at')
  if (error) { console.error('fetchSessionActivityLog:', error); return [] }
  return (data || []).map(r => ({
    id: r.id, practiceActivityId: r.practice_activity_id, stationId: r.station_id,
    startedAt: r.started_at, endedAt: r.ended_at, presentPlayerIds: r.present_player_ids || [],
    adjustedAt: r.adjusted_at,
  }))
}

// Enhancement 6, Drill Performance Insights. Batch card summaries (one call
// per owned-drill shelf, never per card) and on-demand full detail -- see
// get_drill_insight_summaries/get_drill_insights in
// supabase/migrations/20260802040000_drill_insight_rpcs.sql.
export async function fetchDrillInsightSummaries(libraryActivityIds) {
  if (!libraryActivityIds || !libraryActivityIds.length) return []
  const { data, error } = await supabase.rpc('get_drill_insight_summaries', { p_library_activity_ids: libraryActivityIds })
  if (error) { console.error('fetchDrillInsightSummaries:', error); return [] }
  return data || []
}
export async function fetchDrillInsights(libraryActivityId) {
  const { data, error } = await supabase.rpc('get_drill_insights', { p_library_activity_id: libraryActivityId })
  if (error) { console.error('fetchDrillInsights:', error); return null }
  return data
}

// Founder metrics dashboard (/admin/metrics). checkIsAdmin() is the real
// gate -- the route redirect is UX only, is_admin() is what the RPCs below
// actually enforce server-side.
export async function checkIsAdmin() {
  const { data, error } = await supabase.rpc('is_admin')
  if (error) { console.error('checkIsAdmin:', error); return false }
  return !!data
}
export async function fetchFounderMetricsSummary(weeks) {
  const { data, error } = await supabase.rpc('get_founder_metrics_summary', { p_weeks: weeks })
  if (error) { console.error('fetchFounderMetricsSummary:', error); return null }
  return data
}
export async function fetchFounderMetricsDetail(weeks) {
  const { data, error } = await supabase.rpc('get_founder_metrics_detail', { p_weeks: weeks })
  if (error) { console.error('fetchFounderMetricsDetail:', error); return null }
  return data
}
// Packaging analytics panel (Founder Metrics): limit hits by feature,
// click-through by catalog ID, and the share of Free coaches who hit a cap
// within 30 days of signup. Admin-only server-side.
export async function fetchFounderPackagingMetrics(weeks) {
  const { data, error } = await supabase.rpc('get_founder_packaging_metrics', { p_weeks: weeks })
  if (error) { console.error('fetchFounderPackagingMetrics:', error); return null }
  return data
}
// admin_users management -- the extensibility path for granting the
// founder-admin right to more users later, no schema change needed.
export async function listAdmins() {
  const { data, error } = await supabase.rpc('list_admins')
  if (error) { console.error('listAdmins:', error); return [] }
  return data || []
}
export async function grantAdmin(email) {
  const { error } = await supabase.rpc('grant_admin', { p_email: email })
  if (error) console.error('grantAdmin:', error)
  return { error }
}
export async function revokeAdmin(userId) {
  const { error } = await supabase.rpc('revoke_admin', { p_user_id: userId })
  if (error) console.error('revokeAdmin:', error)
  return { error }
}
export async function logGoalViewed(teamId) {
  const { error } = await supabase.rpc('log_goal_viewed_event', { p_team_id: teamId })
  if (error) console.error('logGoalViewed:', error)
}

// Entitlements (Run_of_Practice_Entitlement_Architecture_Handoff.md). One
// resolved feature map per session, fetched once and cached client-side by
// src/entitlements.js's useEntitlements() -- these are thin RPC wrappers
// only, no resolution logic lives here (that's resolve_entitlement, server-side).
export async function fetchMyEntitlements() {
  const { data, error } = await supabase.rpc('get_my_entitlements')
  if (error) { console.error('fetchMyEntitlements:', error); return null }
  return data
}
// can_view_goals_for_team is a plain SQL function with no explicit REVOKE,
// so it keeps Postgres's default PUBLIC execute grant (the same reason
// every RLS policy that calls it already works) -- calling it directly
// from the client reuses the one real, authoritative check instead of
// re-deriving a second copy of its role+entitlement logic in JS. Fails
// open (true) on a transport error: this is UI-only defense in depth for
// the nav tab/route guard, the RPCs it protects enforce the real gate
// regardless of what this returns.
export async function checkCanViewGoals(teamId) {
  const { data, error } = await supabase.rpc('can_view_goals_for_team', { p_team_id: teamId })
  if (error) { console.error('checkCanViewGoals:', error); return true }
  return !!data
}
export async function fetchOrganizationEntitlements(organizationId) {
  const { data, error } = await supabase.rpc('get_organization_entitlements', { p_organization_id: organizationId })
  if (error) { console.error('fetchOrganizationEntitlements:', error); return null }
  return data
}
// Proactive check before attempting a personal-drill save, rather than
// attempting the insert and parsing a generic RLS-violation message
// afterward -- there's no way to tell "blocked by the drill-count cap"
// apart from any other RLS rejection from that error text alone.
export async function canCreatePersonalDrill() {
  const { data, error } = await supabase.rpc('can_create_personal_drill')
  if (error) { console.error('canCreatePersonalDrill:', error); return true } // fail open -- the RLS policy is still the real gate either way
  return !!data
}
// Packaging Phase C (2026-10-14). Same convention as canCreatePersonalDrill:
// client checks are UX only and fail open; the server's cap triggers and
// RPC guards are the real gate and refuse with ENTITLEMENT_* codes.
export async function canCreatePersonalTemplate() {
  const { data, error } = await supabase.rpc('can_create_personal_template')
  if (error) { console.error('canCreatePersonalTemplate:', error); return true }
  return !!data
}
// The resolved feature map for a team's owning subject (the owner, or the
// org), so an assistant sees the team's plan rather than their own.
export async function fetchTeamEntitlements(teamId) {
  const { data, error } = await supabase.rpc('get_team_entitlements', { p_team_id: teamId })
  if (error) { console.error('fetchTeamEntitlements:', error); return null }
  return data
}
export async function fetchTeamHistoryHiddenCount(teamId) {
  const { data, error } = await supabase.rpc('get_team_history_hidden_count', { p_team_id: teamId })
  if (error) { console.error('fetchTeamHistoryHiddenCount:', error); return 0 }
  return data || 0
}
// Fails open (visible) so a transport error never hides a practice.
export async function checkPracticeHistoryVisible(practiceId) {
  const { data, error } = await supabase.rpc('practice_history_visible', { p_practice_id: practiceId })
  if (error) { console.error('checkPracticeHistoryVisible:', error); return true }
  return data !== false
}
// Packaging Phase D: value-moment inputs and the per-coach upsell state
// (impressions, dismissals, snoozes, small trigger counters). The state is
// read off the coach's own profile row and written only through
// update_upsell_state; every helper fails quietly so a hiccup never
// affects the screen around it.
export async function fetchTeamCompletedSessionCount(teamId) {
  const { data, error } = await supabase.rpc('get_team_completed_session_count', { p_team_id: teamId })
  if (error) { console.error('fetchTeamCompletedSessionCount:', error); return 0 }
  return data || 0
}
export async function fetchUpsellState(userId) {
  const { data, error } = await supabase.from('profiles').select('upsell_state').eq('id', userId).maybeSingle()
  if (error) { console.error('fetchUpsellState:', error); return null }
  return (data && data.upsell_state) || {}
}
export async function updateUpsellState(action, key, value) {
  const { data, error } = await supabase.rpc('update_upsell_state', { p_action: action, p_key: key, p_value: value == null ? null : String(value) })
  if (error) { console.error('updateUpsellState:', error); return null }
  return data
}
// Packaging Phase E (downgrade): the caller's personal-team cap and chosen
// active team (null on error, so the chooser never blocks on a hiccup),
// and the one write path for that choice (30-day switch rule enforced
// server-side; a refusal comes back as ENTITLEMENT_LIMIT:teams.personal_count).
export async function fetchMyTeamPlanStatus() {
  const { data, error } = await supabase.rpc('get_my_team_plan_status')
  if (error) { console.error('fetchMyTeamPlanStatus:', error); return null }
  return data
}
export async function setActivePersonalTeam(teamId) {
  const { error } = await supabase.rpc('set_active_personal_team', { p_team_id: teamId })
  if (error) console.error('setActivePersonalTeam:', error)
  return { error }
}
// Self-serve billing (2026-10-15). Stripe is only ever reached through
// Edge Functions; these return { url } to redirect to, or { error } with a
// message that is safe to show.
export async function fetchMyBilling() {
  const { data, error } = await supabase.rpc('get_my_billing')
  if (error) { console.error('fetchMyBilling:', error); return null }
  return data
}
// Self-serve account deletion: what the confirmation shows, then the
// deletion itself. choices is { [teamId]: another coach's user id | 'delete' }
// for each team shared with other coaches.
export async function fetchAccountDeletionSummary() {
  const { data, error } = await supabase.rpc('get_account_deletion_summary')
  if (error) { console.error('fetchAccountDeletionSummary:', error); return null }
  return data
}
export function deleteOwnAccount(choices) { return invokeFunction('delete-account', { choices }) }
async function invokeFunction(name, body) {
  const { data, error } = await supabase.functions.invoke(name, { body: body || {} })
  if (error) {
    let message = 'Something went wrong. Try again.'
    try { const ctx = error.context && await error.context.json(); if (ctx && ctx.error) message = ctx.error } catch { /* keep default */ }
    console.error(name + ':', error)
    return { error: message }
  }
  return data || {}
}
export function startProCheckout(interval) { return invokeFunction('stripe-checkout', { interval }) }
export function openBillingPortal() { return invokeFunction('stripe-portal') }
// Admin-only (re-checked server-side): payments, credit, refunds.
export function adminBilling(body) { return invokeFunction('stripe-admin', body) }
export async function adminGetBilling(userId) {
  const { data, error } = await supabase.rpc('admin_get_billing', { p_user_id: userId })
  if (error) { console.error('adminGetBilling:', error); return null }
  return data
}
export async function adminGrantProTime(userId, days, reason) {
  const { error } = await supabase.rpc('admin_grant_pro_time', { p_user_id: userId, p_days: days, p_reason: reason })
  if (error) console.error('adminGrantProTime:', error)
  return { error }
}
export async function adminRevokeProGrant(grantId) {
  const { error } = await supabase.rpc('admin_revoke_pro_grant', { p_grant_id: grantId })
  if (error) console.error('adminRevokeProGrant:', error)
  return { error }
}
// Partner program.
export async function submitPartnerApplication({ name, email, sport, teamLevel, message }) {
  const { error } = await supabase.rpc('submit_partner_application', { p_name: name, p_email: email, p_sport: sport || null, p_team_level: teamLevel || null, p_message: message || null })
  if (error) console.error('submitPartnerApplication:', error)
  return { error }
}
export async function adminListPartners() {
  const { data, error } = await supabase.rpc('admin_list_partners')
  if (error) { console.error('adminListPartners:', error); return [] }
  return data || []
}
export async function adminPartnerRenewalsDue() {
  const { data, error } = await supabase.rpc('admin_partner_renewals_due')
  if (error) { console.error('adminPartnerRenewalsDue:', error); return 0 }
  return data || 0
}
export async function adminDecidePartner(applicationId, action, note) {
  const { error } = await supabase.rpc('admin_decide_partner', { p_application_id: applicationId, p_action: action, p_note: note || null })
  if (error) console.error('adminDecidePartner:', error)
  return { error }
}
// Insert-only upsell analytics. Fire-and-forget: a failed log never
// affects the screen that triggered it.
export function logEntitlementEvent({ userId, teamId, event, catalogId, featureKey }) {
  if (!userId || !event) return
  supabase.from('entitlement_events').insert({
    user_id: userId, team_id: teamId || null, event, catalog_id: catalogId || null, feature_key: featureKey || null,
  }).then(({ error }) => { if (error) console.error('logEntitlementEvent:', error) })
}
// Admin-only (is_admin() re-checked server-side inside every RPC below) --
// the write surface for the future QA entitlement simulator (handoff §6).
export async function adminGetEntitlements(subjectType, userId, organizationId) {
  const { data, error } = await supabase.rpc('admin_get_entitlements', {
    p_subject_type: subjectType, p_user_id: userId, p_organization_id: organizationId,
  })
  if (error) { console.error('adminGetEntitlements:', error); return null }
  return data
}
export async function adminSetPlan(subjectType, userId, organizationId, bundleKey) {
  const { error } = await supabase.rpc('admin_set_plan', {
    p_subject_type: subjectType, p_user_id: userId, p_organization_id: organizationId, p_bundle_key: bundleKey,
  })
  if (error) console.error('adminSetPlan:', error)
  return { error }
}
export async function adminAssignCohort(subjectType, userId, organizationId, cohortBundleKey, reason) {
  const { error } = await supabase.rpc('admin_assign_cohort', {
    p_subject_type: subjectType, p_user_id: userId, p_organization_id: organizationId,
    p_cohort_bundle_key: cohortBundleKey, p_reason: reason ?? null,
  })
  if (error) console.error('adminAssignCohort:', error)
  return { error }
}
export async function adminGrantOverride(subjectType, userId, organizationId, featureKey, state, limitValue, reason, expiresAt) {
  const { error } = await supabase.rpc('admin_grant_override', {
    p_subject_type: subjectType, p_user_id: userId, p_organization_id: organizationId,
    p_feature_key: featureKey, p_state: state, p_limit_value: limitValue ?? null,
    p_reason: reason ?? null, p_expires_at: expiresAt ?? null,
  })
  if (error) console.error('adminGrantOverride:', error)
  return { error }
}
export async function adminRevokeOverride(subjectType, userId, organizationId, featureKey) {
  const { error } = await supabase.rpc('admin_revoke_override', {
    p_subject_type: subjectType, p_user_id: userId, p_organization_id: organizationId, p_feature_key: featureKey,
  })
  if (error) console.error('adminRevokeOverride:', error)
  return { error }
}
// Entitlement simulator (Phase 5): lookups backing the subject picker.
export async function adminFindUserByEmail(email) {
  const { data, error } = await supabase.rpc('admin_find_user_by_email', { p_email: email })
  if (error) { console.error('adminFindUserByEmail:', error); return null }
  return (data && data[0]) || null
}
export async function adminListOrganizations() {
  const { data, error } = await supabase.rpc('admin_list_organizations')
  if (error) { console.error('adminListOrganizations:', error); return [] }
  return data || []
}
// entitlement_bundles/features are plain select-to-authenticated tables
// (Phase 2) -- registry metadata, not sensitive -- so these are direct
// table reads, not RPCs, same as any other read-only reference data in
// this file.
export async function fetchEntitlementBundles() {
  const { data, error } = await supabase.from('entitlement_bundles').select('*').order('bundle_key')
  if (error) { console.error('fetchEntitlementBundles:', error); return [] }
  return data || []
}
export async function fetchFeatureRegistry() {
  const { data, error } = await supabase.from('features').select('*').order('category').order('feature_key')
  if (error) { console.error('fetchFeatureRegistry:', error); return [] }
  return data || []
}
// Single-row global entitlement settings (packaging handoff, 2026-10-14):
// founding_cohort_cutoff decides whether a new signup joins the
// founding_coach cohort. Select-only for authenticated; writes go through
// admin_set_founding_cutoff, which re-checks is_admin().
export async function fetchEntitlementSettings() {
  const { data, error } = await supabase.from('entitlement_settings').select('*').maybeSingle()
  if (error) { console.error('fetchEntitlementSettings:', error); return null }
  return data
}
export async function adminSetFoundingCutoff(cutoff) {
  const { error } = await supabase.rpc('admin_set_founding_cutoff', { p_cutoff: cutoff })
  if (error) console.error('adminSetFoundingCutoff:', error)
  return { error }
}

// Org Experience (ROP-Org-Experience-Handoff.md). myOrgs (director
// memberships) already comes back from fetchLibraryData -- these cover the
// rest: pending invites, org-scoped team/staff/player writes, and the
// invite lifecycle. All authorization happens server-side in the RPCs;
// nothing here re-derives a permission check client-side.
// Real bug found live: this had no filter beyond status='pending', so a
// director querying it saw every pending invite for orgs they administer
// Org creation itself was never covered by the handoff's RPC list (it's
// entirely upstream of everything org-scoped) -- organizations_insert_self
// already permits a direct authenticated insert (created_by = auth.uid()),
// and handle_new_organization's trigger auto-adds the creator to org_staff
// as director, so a plain insert is enough; no new RPC needed.
export async function createOrganization(coachId, name) {
  const { data, error } = await supabase.from('organizations').insert({ name, created_by: coachId }).select().single()
  if (error) console.error('createOrganization:', error)
  return { data, error }
}
// organizations_update_admin's RLS already permits a director to update
// directly (is_org_admin(id)) -- no RPC needed, same as createOrganization.
export async function updateOrganization(organizationId, { name, sports, color }) {
  const { error } = await supabase.from('organizations').update({ name, sports: sports || [], color: color || null }).eq('id', organizationId)
  if (error) console.error('updateOrganization:', error)
  return { error }
}
export const ORG_ROLE_LABELS = { director: 'Director', admin: 'Admin' }
// Current org_staff membership list (director view) -- profiles_select_org_co_member's
// RLS already lets a fellow org member read these profile rows.
export async function fetchOrgMembers(organizationId) {
  // Real bug found live: org_staff has two FKs to profiles (user_id AND
  // invited_by), so the bare "profiles(...)" embed shorthand was ambiguous
  // -- PostgREST can't tell which relationship to follow, errors, and this
  // silently returned [] every time (explaining why nobody showed up, not
  // just the reporting coach specifically). Disambiguated with the
  // constraint-name hint.
  const { data, error } = await supabase.from('org_staff').select('id, user_id, role, created_at, profiles!org_staff_user_id_fkey(first_name, last_name, email)').eq('organization_id', organizationId).is('archived_at', null).order('created_at')
  if (error) { console.error('fetchOrgMembers:', error); return [] }
  return (data || []).map(m => ({ id: m.id, userId: m.user_id, role: m.role, createdAt: m.created_at, email: m.profiles ? m.profiles.email : '', name: m.profiles ? ((m.profiles.first_name && m.profiles.last_name) ? (m.profiles.first_name + ' ' + m.profiles.last_name) : (m.profiles.email || 'A director')) : 'A director' }))
}
export async function setOrgMemberRole(orgStaffId, role) {
  const { error } = await supabase.rpc('set_org_member_role', { p_org_staff_id: orgStaffId, p_role: role })
  if (error) console.error('setOrgMemberRole:', error)
  return { error }
}
export async function removeOrgMember(orgStaffId) {
  const { error } = await supabase.rpc('remove_org_member', { p_org_staff_id: orgStaffId })
  if (error) console.error('removeOrgMember:', error)
  return { error }
}
// Invitee's view: pending org invites addressed to this coach's own verified
// email. Called from fetchLibraryData (its only call site -- easy to miss
// with a same-file grep, which is exactly how this got wrongly deleted as
// "dead code" once already; see BUILD-STATUS.md Decision History) so every
// refreshLibrary() pulls this in alongside the rest of library data, same
// as the pending-invite card on Home.
//
// (org_invites_select's RLS deliberately allows a director to see every
// pending invite for orgs they administer, needed for the *sent*-invites
// list below -- narrowed here to the caller's own verified email so a
// stranger's pending invite for the same org never gets surfaced as if it
// were addressed to the viewer.)
export async function fetchPendingOrgInvites() {
  const { data: userData } = await supabase.auth.getUser()
  const myEmail = userData && userData.user ? userData.user.email : null
  if (!myEmail) return []
  const { data, error } = await supabase.from('org_invites').select('id, organization_id, team_id, team_role, role, invited_by, created_at, organizations(id, name)').eq('status', 'pending').ilike('email', myEmail)
  if (error) { console.error('fetchPendingOrgInvites:', error); return [] }
  return (data || []).map(i => ({ id: i.id, organizationId: i.organization_id, organizationName: i.organizations ? i.organizations.name : '', teamId: i.team_id, teamRole: i.team_role, role: i.role, invitedBy: i.invited_by, createdAt: i.created_at }))
}
// Director's view: every pending invite this org has sent (org_invites_select
// RLS shows these to any is_org_admin of the org, separate from the
// invitee-facing fetchPendingOrgInvites above).
export async function fetchOrgSentInvites(organizationId) {
  const { data, error } = await supabase.from('org_invites').select('id, email, team_id, team_role, role, created_at').eq('organization_id', organizationId).eq('status', 'pending').order('created_at', { ascending: false })
  if (error) { console.error('fetchOrgSentInvites:', error); return [] }
  return (data || []).map(i => ({ id: i.id, email: i.email, teamId: i.team_id, teamRole: i.team_role, role: i.role, createdAt: i.created_at }))
}
export async function orgInviteCoach(organizationId, email, teamId, teamRole, orgRole) {
  const { data, error } = await supabase.rpc('org_invite_coach', { p_organization_id: organizationId, p_email: email, p_team_id: teamId || null, p_team_role: teamRole || null, p_org_role: orgRole || 'director' })
  if (error) console.error('orgInviteCoach:', error)
  return { data, error }
}
export async function acceptOrgInvite(inviteId) {
  const { error } = await supabase.rpc('accept_org_invite', { p_invite_id: inviteId })
  if (error) console.error('acceptOrgInvite:', error)
  return { error }
}
export async function declineOrgInvite(inviteId) {
  const { error } = await supabase.rpc('decline_org_invite', { p_invite_id: inviteId })
  if (error) console.error('declineOrgInvite:', error)
  return { error }
}
// Director-side retraction of an invite that's stuck pending (e.g. the
// notification email never arrived) -- gated on is_org_admin, not the
// invitee's own email, since it's the sender who needs to clear it.
export async function cancelOrgInvite(inviteId) {
  const { error } = await supabase.rpc('cancel_org_invite', { p_invite_id: inviteId })
  if (error) console.error('cancelOrgInvite:', error)
  return { error }
}
export async function orgCreateTeam(organizationId, { name, sport, seasonLabel, startDate, endDate, timezone, colorPrimary, colorSecondary }) {
  const { data, error } = await supabase.rpc('org_create_team', {
    p_organization_id: organizationId, p_name: name, p_sport: sport || 'General',
    p_season_label: seasonLabel || null, p_start_date: startDate || null, p_end_date: endDate || null,
    p_timezone: timezone || null, p_color_primary: colorPrimary || null, p_color_secondary: colorSecondary || null,
  })
  if (error) console.error('orgCreateTeam:', error)
  return { data, error }
}
// Org-wide practices-run rollup for the Org Home page (handoff Sec 4.3) --
// reuses the founder-metrics RPC pattern (weekly counts), scoped to one
// org's teams instead of the whole platform. is_org_member(organizationId)
// gates it, not is_admin().
export async function fetchOrgWeeklyPracticeRollup(organizationId, weeks) {
  const { data, error } = await supabase.rpc('get_org_weekly_practice_rollup', { p_organization_id: organizationId, p_weeks: weeks || 8 })
  if (error) { console.error('fetchOrgWeeklyPracticeRollup:', error); return [] }
  return data || []
}

// ─────────────────────────────────────────────────────────────────────────────
// Benchmarks (ROP-Benchmarks handoff). Data-access layer over the schema and
// RPCs in migrations 20260908000000 / 20260908000100. Every write is a
// SECURITY DEFINER RPC (the server authorizes and computes); reads of
// definitions and assessment lists are RLS-scoped direct selects.
// ─────────────────────────────────────────────────────────────────────────────

export function mapBenchmarkVersion(v) {
  if (!v) return null
  return {
    id: v.id, benchmarkId: v.benchmark_id, versionNumber: v.version_number,
    metricType: v.metric_type, direction: v.direction, resultRule: v.result_rule,
    scoredAttempts: v.scored_attempts, opportunitiesPerSet: v.opportunities_per_set,
    rubricLevels: v.rubric_levels || null,
    scoreMin: v.score_min, scoreMax: v.score_max, scoreIncrement: v.score_increment,
    displayUnit: v.display_unit, instructions: v.instructions,
    protocolConditions: v.protocol_conditions || null, invalidGuidance: v.invalid_guidance,
    plannedMinutes: v.planned_minutes, equipmentSnapshot: v.equipment_snapshot || [],
    skillTagIds: v.skill_tag_ids || [], tagSnapshot: v.tag_snapshot || [],
    titleSnapshot: v.title_snapshot, metadataCorrections: v.metadata_corrections || [],
    firstUsedAt: v.first_used_at, supersededBy: v.superseded_by, createdAt: v.created_at,
  }
}
function mapBenchmark(b) {
  if (!b) return null
  const versions = (b.benchmark_versions || []).slice().sort((a, c) => c.version_number - a.version_number).map(mapBenchmarkVersion)
  return {
    id: b.id, ownerUserId: b.owner_user_id, organizationId: b.organization_id,
    sport: b.sport, title: b.title, subjectMode: b.subject_mode,
    sourceDrillId: b.source_drill_id, sourceBenchmarkId: b.source_benchmark_id,
    createdBy: b.created_by, createdAt: b.created_at, archivedAt: b.archived_at,
    versions, latestVersion: versions[0] || null,
  }
}

// Library list of benchmark definitions the caller can see (own, org, or via a
// team that adopted them). Includes every version so the detail view and the
// Builder picker can pin one.
export async function fetchBenchmarks() {
  const { data, error } = await supabase
    .from('benchmarks')
    .select('*, benchmark_versions(*)')
    .order('created_at', { ascending: false })
  if (error) { console.error('fetchBenchmarks:', error); return [] }
  return (data || []).map(mapBenchmark)
}

export async function fetchBenchmark(benchmarkId) {
  if (!benchmarkId) return null
  const { data, error } = await supabase
    .from('benchmarks')
    .select('*, benchmark_versions(*)')
    .eq('id', benchmarkId)
    .maybeSingle()
  if (error) { console.error('fetchBenchmark:', error); return null }
  return mapBenchmark(data)
}

// A team's adopted benchmarks, each with its currently adopted version. Used by
// the team-scoped Library results view, the Builder picker, and Measure Again.
export async function fetchTeamBenchmarks(teamId) {
  if (!teamId) return []
  const { data, error } = await supabase
    .from('team_benchmarks')
    .select('*, benchmarks(*, benchmark_versions(*))')
    .eq('team_id', teamId)
    .is('archived_at', null)
  if (error) { console.error('fetchTeamBenchmarks:', error); return [] }
  return (data || []).map(tb => {
    const benchmark = mapBenchmark(tb.benchmarks)
    return {
      id: tb.id, teamId: tb.team_id, benchmarkId: tb.benchmark_id,
      adoptedVersionId: tb.adopted_version_id, baselineAssessmentId: tb.baseline_assessment_id,
      createdAt: tb.created_at,
      benchmark,
      adoptedVersion: (benchmark && benchmark.versions || []).find(v => v.id === tb.adopted_version_id) || (benchmark && benchmark.latestVersion) || null,
    }
  })
}

// Finalized + recording assessments for a team benchmark, newest first,
// paginated (handoff 9.2: 25 initially, Load more). No attempt data here.
export async function fetchBenchmarkAssessments(teamId, benchmarkId, { limit = 25, before = null } = {}) {
  if (!teamId || !benchmarkId) return []
  let q = supabase
    .from('benchmark_assessments')
    .select('*')
    .eq('team_id', teamId)
    .eq('benchmark_id', benchmarkId)
    .order('measured_at', { ascending: false })
    .limit(limit)
  if (before) q = q.lt('measured_at', before)
  const { data, error } = await q
  if (error) { console.error('fetchBenchmarkAssessments:', error); return [] }
  return (data || []).map(a => ({
    id: a.id, teamId: a.team_id, benchmarkId: a.benchmark_id, protocolVersionId: a.protocol_version_id,
    liveSessionId: a.live_session_id, practiceId: a.practice_id, label: a.label,
    measuredAt: a.measured_at, measuredLocalDate: a.measured_local_date, timezone: a.timezone,
    state: a.state, underCorrection: a.under_correction,
    conditionsNote: a.conditions_note,
    excludedFromComparisons: a.excluded_from_comparisons, excludedReason: a.excluded_reason,
    createdAt: a.created_at, finalizedAt: a.finalized_at,
  }))
}

export async function fetchBenchmarkTargetRevisions(teamBenchmarkId, protocolVersionId) {
  if (!teamBenchmarkId) return []
  let q = supabase.from('benchmark_target_revisions').select('*').eq('team_benchmark_id', teamBenchmarkId).order('effective_at', { ascending: false })
  if (protocolVersionId) q = q.eq('protocol_version_id', protocolVersionId)
  const { data, error } = await q
  if (error) { console.error('fetchBenchmarkTargetRevisions:', error); return [] }
  return (data || []).map(t => ({
    id: t.id, teamBenchmarkId: t.team_benchmark_id, protocolVersionId: t.protocol_version_id,
    thresholdValue: t.threshold_value, thresholdProportion: t.threshold_proportion,
    thresholdLevelOrder: t.threshold_level_order, attainmentPercent: t.attainment_percent,
    seasonLabel: t.season_label, effectiveAt: t.effective_at, createdBy: t.created_by,
  }))
}

// ── Definition writes ──────────────────────────────────────────────────────
// `protocol` is the raw jsonb the RPC expects (snake_case keys): metric_type,
// direction, result_rule, scored_attempts, opportunities_per_set, rubric_levels,
// score_min, score_max, score_increment, display_unit, instructions,
// protocol_conditions, invalid_guidance, planned_minutes, equipment_snapshot,
// skill_tag_ids, tag_snapshot.
export async function createBenchmark({ organizationId = null, sport, title, subjectMode, protocol, sourceDrillId = null, sourceBenchmarkId = null }) {
  const { data, error } = await supabase.rpc('create_benchmark', {
    p_organization_id: organizationId, p_sport: sport || 'General', p_title: title,
    p_subject_mode: subjectMode, p_protocol: protocol,
    p_source_drill_id: sourceDrillId, p_source_benchmark_id: sourceBenchmarkId,
  })
  if (error) console.error('createBenchmark:', error)
  return { data, error }
}
export async function createBenchmarkVersion(benchmarkId, protocol) {
  const { data, error } = await supabase.rpc('create_benchmark_version', { p_benchmark_id: benchmarkId, p_protocol: protocol })
  if (error) console.error('createBenchmarkVersion:', error)
  return { data, error }
}
export async function correctBenchmarkVersionWording(versionId, { instructions = null, title = null, note = null }) {
  const { data, error } = await supabase.rpc('correct_benchmark_version_wording', {
    p_version_id: versionId, p_instructions: instructions, p_title: title, p_note: note,
  })
  if (error) console.error('correctBenchmarkVersionWording:', error)
  return { data, error }
}
export async function archiveBenchmark(id) {
  const { error } = await supabase.from('benchmarks').update({ archived_at: new Date().toISOString() }).eq('id', id)
  if (error) console.error('archiveBenchmark:', error)
  return { error }
}
export async function restoreBenchmark(id) {
  const { error } = await supabase.from('benchmarks').update({ archived_at: null }).eq('id', id)
  if (error) console.error('restoreBenchmark:', error)
  return { error }
}
export async function adoptBenchmarkForTeam(benchmarkId, teamId, versionId) {
  const { data, error } = await supabase.rpc('adopt_benchmark_for_team', { p_benchmark_id: benchmarkId, p_team_id: teamId, p_version_id: versionId })
  if (error) console.error('adoptBenchmarkForTeam:', error)
  return { data, error }
}

// ── Assessment lifecycle ──────────────────────────────────────────────────
export async function resolveBenchmarkAssessment({
  teamId, benchmarkId, versionId, occurrenceKey,
  practiceId = null, practiceActivityId = null, stationId = null, liveSessionId = null,
  label = null, measuredAt = null, measuredLocalDate = null, timezone = null,
  joinAssessmentId = null, standalone = false,
}) {
  const { data, error } = await supabase.rpc('resolve_benchmark_assessment', {
    p_team_id: teamId, p_benchmark_id: benchmarkId, p_version_id: versionId, p_occurrence_key: occurrenceKey,
    p_practice_id: practiceId, p_practice_activity_id: practiceActivityId, p_station_id: stationId,
    p_live_session_id: liveSessionId, p_label: label,
    p_measured_at: measuredAt || new Date().toISOString(), p_measured_local_date: measuredLocalDate,
    p_timezone: timezone, p_join_assessment_id: joinAssessmentId, p_standalone: standalone,
  })
  if (error) console.error('resolveBenchmarkAssessment:', error)
  return { data, error }
}
export async function getBenchmarkAssessment(assessmentId) {
  const { data, error } = await supabase.rpc('get_benchmark_assessment', { p_assessment_id: assessmentId })
  if (error) { console.error('getBenchmarkAssessment:', error); return { error } }
  return { data }
}
export async function addBenchmarkParticipant(assessmentId, playerId) {
  const { data, error } = await supabase.rpc('add_benchmark_participant', { p_assessment_id: assessmentId, p_player_id: playerId })
  if (error) console.error('addBenchmarkParticipant:', error)
  return { data, error }
}
export async function saveBenchmarkAttempt({
  assessmentId, participantId, slotIndex,
  valueNumeric = null, successes = null, opportunities = null, rubricLevelId = null,
  valid = true, invalidReason = null, clientOperationId, expectedRowVersion = null,
}) {
  const { data, error } = await supabase.rpc('save_benchmark_attempt', {
    p_assessment_id: assessmentId, p_participant_id: participantId, p_slot_index: slotIndex,
    p_value_numeric: valueNumeric, p_successes: successes, p_opportunities: opportunities,
    p_rubric_level_id: rubricLevelId, p_valid: valid, p_invalid_reason: invalidReason,
    p_client_operation_id: clientOperationId, p_expected_row_version: expectedRowVersion,
  })
  if (error) { console.error('saveBenchmarkAttempt:', error); return { error } }
  return { data }
}
export async function setBenchmarkParticipantStatus(participantId, status, conditionsNote = null) {
  const { data, error } = await supabase.rpc('set_benchmark_participant_status', { p_participant_id: participantId, p_status: status, p_conditions_note: conditionsNote })
  if (error) console.error('setBenchmarkParticipantStatus:', error)
  return { data, error }
}
export async function setBenchmarkCollectiveParticipants(participantId, playerIds, note = null) {
  const { data, error } = await supabase.rpc('set_benchmark_collective_participants', { p_participant_id: participantId, p_player_ids: playerIds, p_note: note })
  if (error) console.error('setBenchmarkCollectiveParticipants:', error)
  return { data, error }
}
export async function finalizeBenchmarkAssessment(assessmentId, confirmIncomplete = false) {
  const { data, error } = await supabase.rpc('finalize_benchmark_assessment', { p_assessment_id: assessmentId, p_confirm_incomplete: confirmIncomplete })
  if (error) { console.error('finalizeBenchmarkAssessment:', error); return { error } }
  return { data }
}
export async function reopenBenchmarkAssessment(assessmentId) {
  const { data, error } = await supabase.rpc('reopen_benchmark_assessment', { p_assessment_id: assessmentId })
  if (error) console.error('reopenBenchmarkAssessment:', error)
  return { data, error }
}
export async function archiveBenchmarkAssessment(assessmentId) {
  const { data, error } = await supabase.rpc('archive_benchmark_assessment', { p_assessment_id: assessmentId })
  if (error) console.error('archiveBenchmarkAssessment:', error)
  return { data, error }
}
export async function restoreBenchmarkAssessment(assessmentId) {
  const { data, error } = await supabase.rpc('restore_benchmark_assessment', { p_assessment_id: assessmentId })
  if (error) console.error('restoreBenchmarkAssessment:', error)
  return { data, error }
}
export async function setBenchmarkAssessmentExclusion(assessmentId, excluded, reason = null) {
  const { data, error } = await supabase.rpc('set_benchmark_assessment_exclusion', { p_assessment_id: assessmentId, p_excluded: excluded, p_reason: reason })
  if (error) console.error('setBenchmarkAssessmentExclusion:', error)
  return { data, error }
}
export async function setTeamBenchmarkTarget(teamBenchmarkId, protocolVersionId, { thresholdValue = null, thresholdProportion = null, thresholdLevelOrder = null, attainmentPercent = null, seasonLabel = null }) {
  const { data, error } = await supabase.rpc('set_team_benchmark_target', {
    p_team_benchmark_id: teamBenchmarkId, p_protocol_version_id: protocolVersionId,
    p_threshold_value: thresholdValue, p_threshold_proportion: thresholdProportion,
    p_threshold_level_order: thresholdLevelOrder, p_attainment_percent: attainmentPercent, p_season_label: seasonLabel,
  })
  if (error) console.error('setTeamBenchmarkTarget:', error)
  return { data, error }
}
export async function setTeamBenchmarkBaseline(teamBenchmarkId, assessmentId) {
  const { data, error } = await supabase.rpc('set_team_benchmark_baseline', { p_team_benchmark_id: teamBenchmarkId, p_assessment_id: assessmentId })
  if (error) console.error('setTeamBenchmarkBaseline:', error)
  return { data, error }
}

// ── Scoped recording grants ───────────────────────────────────────────────
export async function createBenchmarkRecordingGrant(assessmentId, { subjectScope, playerIds = [], attributionLabel = null }) {
  const { data, error } = await supabase.rpc('create_benchmark_recording_grant', {
    p_assessment_id: assessmentId, p_subject_scope: subjectScope, p_player_ids: playerIds, p_attribution_label: attributionLabel,
  })
  if (error) console.error('createBenchmarkRecordingGrant:', error)
  return { data, error } // data.token is the one-time bearer; build the link client-side
}
export async function revokeBenchmarkRecordingGrant(grantId) {
  const { data, error } = await supabase.rpc('revoke_benchmark_recording_grant', { p_grant_id: grantId })
  if (error) console.error('revokeBenchmarkRecordingGrant:', error)
  return { data, error }
}
export async function listBenchmarkRecordingGrants(assessmentId) {
  const { data, error } = await supabase.rpc('list_benchmark_recording_grants', { p_assessment_id: assessmentId })
  if (error) { console.error('listBenchmarkRecordingGrants:', error); return { error } }
  return { data }
}

// ── Participant reservations (design system v1 SS11: "Being recorded by") ──
export async function reserveBenchmarkParticipant(participantId, takeOver = false) {
  const { data, error } = await supabase.rpc('reserve_benchmark_participant', { p_participant_id: participantId, p_take_over: takeOver })
  if (error) { console.error('reserveBenchmarkParticipant:', error); return { error } }
  return { data }
}
export async function releaseBenchmarkParticipant(participantId) {
  const { data, error } = await supabase.rpc('release_benchmark_participant', { p_participant_id: participantId })
  if (error) console.error('releaseBenchmarkParticipant:', error)
  return { data, error }
}
export async function reserveBenchmarkParticipantByToken(token, participantId, takeOver = false) {
  const { data, error } = await supabase.rpc('reserve_benchmark_participant_by_token', { p_token: token, p_participant_id: participantId, p_take_over: takeOver })
  if (error) { console.error('reserveBenchmarkParticipantByToken:', error); return { error } }
  return { data }
}
export async function releaseBenchmarkParticipantByToken(token, participantId) {
  const { data, error } = await supabase.rpc('release_benchmark_participant_by_token', { p_token: token, p_participant_id: participantId })
  if (error) console.error('releaseBenchmarkParticipantByToken:', error)
  return { data, error }
}

// ── Anonymous helper recording (token) ────────────────────────────────────
export async function getBenchmarkRecordingViewByToken(token) {
  const { data, error } = await supabase.rpc('get_benchmark_recording_view_by_token', { p_token: token })
  if (error) { console.error('getBenchmarkRecordingViewByToken:', error); return { error } }
  return { data }
}
export async function saveBenchmarkAttemptByToken(token, { participantId, slotIndex, valueNumeric = null, successes = null, opportunities = null, rubricLevelId = null, clientOperationId }) {
  const { data, error } = await supabase.rpc('save_benchmark_attempt_by_token', {
    p_token: token, p_participant_id: participantId, p_slot_index: slotIndex,
    p_value_numeric: valueNumeric, p_successes: successes, p_opportunities: opportunities,
    p_rubric_level_id: rubricLevelId, p_client_operation_id: clientOperationId,
  })
  if (error) { console.error('saveBenchmarkAttemptByToken:', error); return { error } }
  return { data }
}

// ── Reporting (Goals & Insights + PlayerProfile) ──────────────────────────
// History access gated server-side by can_view_benchmark_history_for_team
// (== can_view_goals_for_team). The RPCs return canonical attempt values; the
// caller computes official results / comparisons via src/benchmarks.js.
export async function fetchTeamBenchmarkReport(teamId, benchmarkId = null, { limit = 25, before = null } = {}) {
  const { data, error } = await supabase.rpc('get_team_benchmark_report', {
    p_team_id: teamId, p_benchmark_id: benchmarkId, p_limit: limit, p_before: before,
  })
  if (error) { console.error('fetchTeamBenchmarkReport:', error); return { error } }
  return { data }
}
export async function fetchPlayerBenchmarkReport(teamId, playerId) {
  const { data, error } = await supabase.rpc('get_player_benchmark_report', { p_team_id: teamId, p_player_id: playerId })
  if (error) { console.error('fetchPlayerBenchmarkReport:', error); return { error } }
  return { data }
}
