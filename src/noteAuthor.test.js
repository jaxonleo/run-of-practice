import { describe, expect, it } from "vitest";
import { noteAuthorName } from "./noteAuthor.js";

const team = { coaches: [{ userId: "u1", name: "Sam Lee" }, { userId: null, name: "Not Joined" }] };

describe("noteAuthorName", () => {
  it("names the coach who wrote it", () => expect(noteAuthorName({ authorKind: "staff", createdBy: "u1" }, team)).toBe("Sam Lee"));
  it("never credits someone who hasn't joined", () => expect(noteAuthorName({ authorKind: "staff", createdBy: null }, team)).toBe("A coach"));
  it("handles a coach who has left", () => expect(noteAuthorName({ authorKind: "staff", createdBy: "u9" }, team)).toBe("A coach"));
  it("uses the helper's own name", () => expect(noteAuthorName({ authorKind: "anonymous", authorLabel: "Pat" }, team)).toBe("Pat (helper)"));
  it("handles an unsigned helper", () => expect(noteAuthorName({ authorKind: "anonymous" }, team)).toBe("A helper (helper)"));
});
