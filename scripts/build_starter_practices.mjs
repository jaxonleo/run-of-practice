// Writes the ready-made practices the Builder offers, one file for the
// website and an identical one for the iPhone app. Drill wording comes from
// the public library files, so it's written once. After changing a plan
// below or a library file, run:
//   node scripts/build_starter_practices.mjs
// src/starterPractices.test.js fails if either copy is out of date.
import { readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import path from 'node:path'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
export const outputs = ['src/starterPractices.json', 'ios/App/App/Native/starter-practices.json'].map(f => path.join(root, f))

const INTRO = ["Say what today is about", "Check shoes, water and equipment"]
const CLOSER = ["What went well", "One thing to work on at home", "Next practice, then pick up equipment"]

// [sport, name, about, warm-up, extra drill or null, station drills, team drills]
// Three stations and one team drill fit 60 minutes; four and two fit 90.
// Plans add up to 2 minutes less: the live screen gives station blocks an
// intro as long as a transition, which the plan total doesn't count.
const PLANS = [
  ['Baseball', 'First practice of the season', 'Throwing, ground balls, hitting and base running.', 'Throwing Progression Ladder', null,
    ['Ground Ball Fundamentals', 'Tee Work: Bat Path', 'Rounding First Base'], ['Situations Scrimmage']],
  ['Baseball', 'Full team practice', 'Four busy stations, then team defense.', 'Throwing Progression Ladder', 'Infield Pop-Up Priority Calls',
    ['Front Toss Rhythm Rounds', 'Short-Distance Fungo', 'Drop-Step Fly Ball Reads', 'Bucket Target Throws'], ['Cutoffs and Relays', 'Situations Scrimmage']],
  ['Softball', 'First practice of the season', 'Throwing, fielding, hitting and base running.', 'Throwing Progression', null,
    ['Charge and Throw', 'Tee Work: Inside, Middle, Outside', 'Release and Read'], ['21 Outs']],
  ['Softball', 'Full team practice', 'Four busy stations, then team defense.', 'Throwing Progression', 'Pop-Up Priority Calls',
    ['Short Front Toss', 'Four-Corner Ground Balls', 'Drop-Step Fly Balls', 'Sacrifice Bunt Lanes'], ['Bunt Defense: Who Covers What', '21 Outs']],
  ['Basketball', 'First practice of the season', 'Ball handling, passing, shooting and defense.', 'Pound Dribble Series', null,
    ['One-Hand Form Sequence', 'Star Passing', 'Closeout Reps'], ['Continuous 5v5 No Whistle']],
  ['Basketball', 'Full team practice', 'Four skill stations, then team offense and defense.', 'Cone Change-of-Direction Series', 'Partner Pass Series',
    ['Catch-and-Shoot Spots', 'Hesitation and Go', 'Help and Recover 2v2', 'Free Throw Routine Reps'], ['Shell Drill 4v4', 'Continuous 3v2 to 2v1']],
  ['Soccer', 'First practice of the season', 'Touches, passing, finishing and small-sided games.', 'Dribble Maze', null,
    ['Receive and Turn Gates', 'Touch, Touch, Shoot', 'Rondo 4v1'], ['3v3 to Small Goals']],
  ['Soccer', 'Full team practice', 'Four skill stations, then possession and transition.', 'Sole and Inside Touch Grid', 'Passing Gates',
    ['Finishing Circuit', 'Rondo 5v2', 'Move of the Week Progression', 'Defend the Two-on-One'], ['Six-Pass Possession Game', 'Transition 3v2 Waves']],
  ['Football', 'First practice of the season', 'No contact: footwork, catching and ball security.', 'Ladder Footwork Series', null,
    ['Thumbs and Pinkies Catching', 'High and Tight Carry Checks', 'Handoff Exchange Circle'], ['Play Execution on Air']],
  ['Football', 'Full team practice', 'Skill stations, form work on bags, then team plays.', 'Ladder Footwork Series', 'Stance and Get-Off',
    ['Route Tree on Air', 'Drive Block on Bags', 'Shoulder Tackle on the Bag', 'Switch Hands at the Cone'], ['Play Execution on Air', 'Two-Minute Drill']],
  ['Lacrosse', 'First practice of the season', 'Catching, scooping, dodging and shooting.', 'Partner Passing Progression', null,
    ['Rolling Ball Scoops', 'Switch Hands on the Whistle', 'Corner Placement Shooting'], ['Ground Ball to 3v2 Break']],
  ['Lacrosse', 'Full team practice', 'Four skill stations, then team transition.', 'Partner Passing Progression', 'Approach and Breakdown',
    ['Shooting on the Run Arc', 'Scoop and Protect', 'Slide and Fill Triangle', 'Three-Man Star Passing'], ['Four-on-Three Break', 'Full-Field Clear Relay']],
  ['Volleyball', 'First practice of the season', 'Passing, setting, serving and moving together.', 'Partner Platform Pepper', null,
    ['Pass to the Target Cone', 'Setter Triangle', 'Standing Float Serve Progression'], ['Free Ball Transition Pass']],
  ['Volleyball', 'Full team practice', 'Four skill stations, then rallies.', 'Partner Platform Pepper', 'Butterfly Serve Receive',
    ['Hitting Lines from the Pass', 'Back Set Accuracy', 'Block Footwork at the Pin', 'Dig the Hard-Driven Ball'], ['Dig-Set-Hit Continuous', '6v6 Wash Scrimmage']],
]

function libraryDrills() {
  const bySport = {}
  return (sport, name) => {
    bySport[sport] ||= JSON.parse(readFileSync(path.join(root, `ROP-Public-Library-${sport}.json`), 'utf8')).drills
    const d = bySport[sport].find(x => x.name === name)
    if (!d) throw new Error(`${sport}: no drill named "${name}"`)
    const gear = [...d.teamEquipment, ...d.playerGear]
    return { name: d.name, description: d.description + (gear.length ? ` You'll need: ${gear.join(', ')}.` : ''),
      coachingPoints: d.coachingPoints, grouping: d.grouping, numGroups: d.numGroups }
  }
}

export function buildStarters() {
  const drill = libraryDrills()
  const checklist = (name, minutes, items) => ({ type: 'checklist', name, minutes, items })
  const plans = PLANS.map(([sport, name, about, warmup, extra, stations, team]) => {
    const long = stations.length === 4
    const act = (n, minutes) => ({ type: 'activity', minutes, ...drill(sport, n) })
    return {
      id: `${sport}-${long ? 90 : 60}`.toLowerCase(), sport, name, about, minutes: long ? 90 : 60,
      activities: [
        checklist('Intro', long ? 4 : 3, INTRO),
        act(warmup, 8),
        ...(extra ? [act(extra, 10)] : []),
        { type: 'station_block', name: 'Skill stations', stationMinutes: 8, transitionMinutes: 2, stations: stations.map(s => drill(sport, s)) },
        checklist('Water Break', long ? 4 : 3, []),
        ...team.map((t, i) => act(t, long ? 11 - 2 * i : 12)),
        checklist('Closer', 4, CLOSER),
      ],
    }
  })
  const blank = (n, description) => ({ name: n, description, coachingPoints: '', grouping: 'whole', numGroups: null })
  plans.push({
    id: 'general-60', sport: 'General', name: 'Practice outline', about: 'The shape of a good practice for any sport. Fill in your own drills.', minutes: 60,
    activities: [
      checklist('Intro', 3, INTRO),
      { type: 'activity', minutes: 8, ...blank('Warm-up', 'Light movement, then something with the equipment your sport uses.') },
      { type: 'station_block', name: 'Skill stations', stationMinutes: 8, transitionMinutes: 2, stations: [
        blank('Main skill', 'The skill today is about. Small groups, lots of turns.'),
        blank('Second skill', 'Something they already know, at game speed.'),
        blank('Movement', 'Footwork, balance or speed.')] },
      checklist('Water Break', 3, []),
      { type: 'activity', minutes: 12, ...blank('Team play', 'A game or scrimmage that uses today\'s skill.') },
      checklist('Closer', 4, CLOSER),
    ],
  })
  return JSON.stringify(plans, null, 1) + '\n'
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const out = buildStarters()
  for (const f of outputs) { writeFileSync(f, out); console.log('Wrote ' + path.relative(root, f)) }
}
