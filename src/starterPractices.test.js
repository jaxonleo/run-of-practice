// @vitest-environment node
import { describe, it, expect } from "vitest";
import { readFileSync } from "node:fs";
import { buildStarters, outputs } from "../scripts/build_starter_practices.mjs";
import { startersFor, starterActivities, sampleSteps, STARTER_SPORTS } from "./starters.js";
import { sumMins, planningState } from "./constants.js";

describe("ready-made practices", () => {
  it("both copies match the script", () => {
    const fresh = buildStarters();
    for (const f of outputs) expect(readFileSync(f, "utf8")).toBe(fresh);
  });
  it("every plan fills its length and has text on each drill", () => {
    for (const sport of [...STARTER_SPORTS, "Hockey"]) for (const s of startersFor(sport)) {
      const acts = starterActivities(s);
      // The station intro runs live but isn't in the plan total.
      expect(sumMins(acts), s.id).toBe(s.minutes - 2);
      expect(planningState({ scheduledDurationMinutes: s.minutes, activities: acts })).toBe("onTrack");
      const drills = acts.flatMap(a => a.type === "station_block" ? a.stations : a.type === "activity" ? [a] : []);
      drills.forEach(d => { expect(d.name).toBeTruthy(); expect(d.description).toBeTruthy(); });
    }
  });
  it("gives a sport without its own the plain outline", () => {
    expect(startersFor("Hockey").map(s => s.id)).toEqual(["general-60"]);
    expect(startersFor("Softball")).toHaveLength(2);
  });
  it("walks the stations with a transition between each", () => {
    const kinds = sampleSteps(startersFor("Baseball")[0]).map(s => s.kind);
    expect(kinds).toEqual(["activity", "activity", "intro", "stations", "transition", "stations", "transition", "stations", "activity", "activity", "activity"]);
  });
});
