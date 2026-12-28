import { describe, it, expect } from "vitest";
import cases from "./rosterPasteCases.json";
import { parseRoster, markDuplicates } from "./roster.js";
import { POSITIONS_BY_SPORT } from "./constants.js";

describe("pasted rosters", () => {
  it.each(cases.map(c => [c.why, c]))("%s", (_, c) => {
    expect(parseRoster(c.text, POSITIONS_BY_SPORT.Baseball).map(p => [p.firstName, p.lastName, p.jersey, p.positions])).toEqual(c.out);
  });
  it("marks players already there and repeats", () => {
    const out = markDuplicates(parseRoster("sam lee\nAva Cruz\nAva Cruz"), [{ firstName: "Sam", lastName: "Lee" }]);
    expect(out.map(p => p.duplicate)).toEqual([true, false, true]);
  });
});
