// Fills one account with a made-up softball team for Apple's reviewer and for
// screenshots: 12 players, a field, and planned practices for tomorrow and two
// days after that. The account must already exist (this never creates one).
// Run it again any time to bring the practices up to date: it reuses the team
// and only adds a practice when the account has none coming up on that day.
//
// Nothing is assumed about where it runs, so all four are required:
//   PROJECT_REF=<ref> SUPABASE_SERVICE_ROLE_KEY=<its service role key> \
//   DEMO_EMAIL=<account email> node scripts/seed_demo_team.mjs
// Add DRY_RUN=1 to see what it would do.
import { createClient } from '@supabase/supabase-js';
import fs from 'fs';

const { PROJECT_REF, SUPABASE_SERVICE_ROLE_KEY, DEMO_EMAIL, DRY_RUN } = process.env;
if (!PROJECT_REF || !SUPABASE_SERVICE_ROLE_KEY || !DEMO_EMAIL) {
  console.error('Set PROJECT_REF, SUPABASE_SERVICE_ROLE_KEY and DEMO_EMAIL.');
  process.exit(1);
}
const db = createClient(`https://${PROJECT_REF}.supabase.co`, SUPABASE_SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } });
const TEAM = 'Desert Storm 12U', ZONE = 'America/Phoenix', FIELD = 'Cactus Park, Field 3';
const PLAYERS = ['Ava Moreno P/1B', 'Brooke Tran C', 'Callie Reed SS', 'Dani Flores 2B', 'Ellie Novak 3B', 'Faith Kim LF/CF', 'Gabby Ortiz 1B',
  'Harper Boyd RF', 'Izzy Chen CF', 'Jada Wells P/SS', 'Kira Patel 2B/OF', 'Lena Cole C/3B'];
const plans = JSON.parse(fs.readFileSync(new URL('../src/starterPractices.json', import.meta.url)));

const ok = async q => { const { data, error } = await q; if (error) throw error; return data; };
const insert = async (table, row) => (await ok(db.from(table).insert(row).select('id')))[0].id;

async function findUser() {
  for (let page = 1; ; page++) {
    const { data, error } = await db.auth.admin.listUsers({ page, perPage: 200 });
    if (error) throw error;
    const user = data.users.find(u => u.email?.toLowerCase() === DEMO_EMAIL.toLowerCase());
    if (user || data.users.length < 200) return user;
  }
}

async function addPractice(teamId, userId, coachId, location, plan, when) {
  const pid = await insert('practices', { team_id: teamId, created_by: userId, status: 'scheduled', scheduled_at: when.toISOString(),
    scheduled_duration_minutes: plan.minutes, location_id: location, location_name_snapshot: FIELD });
  for (const [position, a] of plan.activities.entries()) {
    const block = a.type === 'station_block';
    const aid = await insert('practice_activities', { practice_id: pid, position, type: a.type, name: a.name, duration_minutes: block ? null : a.minutes,
      description: a.description || null, coaching_points: a.coachingPoints || null, team_staff_id: block ? null : coachId,
      ...(a.type === 'activity' ? { grouping: a.grouping || 'whole', num_groups: a.numGroups || null } : {}) });
    if (a.items?.length) await ok(db.from('practice_activity_checklist_items').insert(a.items.map((text, i) => ({ practice_activity_id: aid, position: i, text }))));
    if (block) {
      const bid = await insert('station_blocks', { practice_activity_id: aid, rotate: true, station_duration_seconds: a.stationMinutes * 60, transition_duration_seconds: a.transitionMinutes * 60 });
      await ok(db.from('stations').insert(a.stations.map((s, i) => ({ station_block_id: bid, position: i, name: s.name, description: s.description || null, coaching_points: s.coachingPoints || null }))));
    }
  }
}

const user = await findUser();
if (!user) { console.error('No account with that email. Create it first (sign in once, or add it in the Supabase dashboard).'); process.exit(1); }
let [team] = await ok(db.from('teams').select('id').eq('owner_user_id', user.id).eq('name', TEAM).is('archived_at', null));
if (DRY_RUN) { console.log(team ? 'Team exists; would add any missing practices.' : 'Would create the team, players, field and practices.'); process.exit(0); }
if (!team) {
  team = { id: await insert('teams', { owner_user_id: user.id, name: TEAM, sport: 'Softball', timezone: ZONE, color_primary: '#7C3AED' }) };
  await ok(db.from('players').insert(PLAYERS.map((p, i) => { const [first_name, last_name, pos] = p.split(' ');
    return { team_id: team.id, first_name, last_name, jersey_number: String([3, 8, 11, 14, 17, 21, 24, 27, 32, 35, 42, 44][i]), positions: pos.split('/') }; })));
}
let [coach] = await ok(db.from('team_staff').select('id').eq('team_id', team.id).eq('user_id', user.id).is('archived_at', null));
if (!coach) {
  const [me] = await ok(db.from('profiles').select('first_name,last_name').eq('id', user.id));
  coach = { id: await insert('team_staff', { team_id: team.id, user_id: user.id, first_name: me?.first_name || 'Coach', last_name: me?.last_name || '', role: 'head_coach', welcomed_at: new Date().toISOString() }) };
}
let [field] = await ok(db.from('locations').select('id').eq('owner_user_id', user.id).eq('name', FIELD).is('archived_at', null));
field ||= { id: await insert('locations', { owner_user_id: user.id, name: FIELD }) };

const softball = plans.filter(p => p.sport === 'Softball');
let added = 0;
for (const [i, days] of [1, 3].entries()) {
  // 5:30 PM in Arizona, which is UTC-7 all year.
  const day = new Date(Date.now() - 7 * 3600e3 + days * 864e5).toISOString().slice(0, 10);
  const when = new Date(`${day}T17:30:00-07:00`);
  const there = await ok(db.from('practices').select('id').eq('team_id', team.id).is('archived_at', null)
    .gte('scheduled_at', new Date(when - 432e5).toISOString()).lte('scheduled_at', new Date(+when + 432e5).toISOString()));
  if (!there.length) { await addPractice(team.id, user.id, coach.id, field.id, softball[i % softball.length], when); added++; }
}
console.log(`Ready: ${TEAM}, ${PLAYERS.length} players, ${added} practice(s) added.`);
