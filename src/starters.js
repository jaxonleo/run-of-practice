import starters from "./starterPractices.json";
import { uid } from "./constants.js";

// Ready-made practices (written by scripts/build_starter_practices.mjs).
// They carry their own drill text and never touch the coach's library or
// template limits.

/** The ones for a sport, or the plain outline for a sport without its own. */
export function startersFor(sport) {
  const own = starters.filter(s => s.sport === sport);
  return own.length ? own : starters.filter(s => s.sport === "General");
}
export const STARTER_SPORTS = [...new Set(starters.map(s => s.sport))].filter(s => s !== "General");

export function starterById(id) { return starters.find(s => s.id === id) || null; }

/** Builder activities for a ready-made practice, new ids every time. */
export function starterActivities(starter, { assignments = [], coachId = "" } = {}) {
  return starter.activities.map(a => {
    if (a.type === "station_block") {
      return { id: uid(), type: "station_block", name: a.name, rotate: true, stationDuration: a.stationMinutes, transitionDuration: a.transitionMinutes,
        stations: a.stations.map(s => ({ id: uid(), name: s.name, activityName: s.name, coachId: "", sublocationId: "", assignments: [],
          description: s.description, coachingPoints: s.coachingPoints, grouping: s.grouping, numGroups: s.numGroups || 2, equipment: [], playerGear: "" })) };
    }
    const base = { id: uid(), type: a.type, name: a.name, duration: a.minutes, assignments, coachId, notes: "" };
    if (a.type === "checklist") return { ...base, items: a.items.map(text => ({ id: uid(), text, done: false })) };
    return { ...base, sublocationId: "", description: a.description, coachingPoints: a.coachingPoints, grouping: a.grouping, numGroups: a.numGroups || 2, equipment: [], playerGear: "" };
  });
}

/** Every step of a practice in the order the live screen takes them. */
export function sampleSteps(starter) {
  const steps = [];
  starter.activities.forEach((a, act) => {
    if (a.type !== "station_block") { steps.push({ act, kind: "activity", seconds: a.minutes * 60 }); return; }
    steps.push({ act, kind: "intro", seconds: a.transitionMinutes * 60, timed: true });
    a.stations.forEach((_, rotation) => {
      if (rotation) steps.push({ act, kind: "transition", rotation, seconds: a.transitionMinutes * 60, timed: true });
      steps.push({ act, kind: "stations", rotation, seconds: a.stationMinutes * 60 });
    });
  });
  return steps;
}
