// Reads a pasted roster: one player a line, typed or copied from a
// spreadsheet, an email or another app. The iPhone app follows the same
// rules (RosterPaste.swift), checked against src/rosterPasteCases.json.

const HEADER = { "first name": "first", "first": "first", "firstname": "first", "last name": "last", "last": "last", "lastname": "last", "surname": "last",
  "name": "name", "player": "name", "player name": "name", "full name": "name", "#": "jersey", "no": "jersey", "no.": "jersey", "number": "jersey", "jersey": "jersey", "jersey #": "jersey", "jersey number": "jersey",
  "position": "pos", "positions": "pos", "pos": "pos" };
export const ROSTER_PASTE_MAX = 60;

const isNumber = s => /^#?\d{1,3}$/.test(s);
const clean = s => s.trim().replace(/^"(.*)"$/, "$1").trim();
const words = s => s.split(/\s+/).filter(Boolean);

/** The position codes in a field, or null when it isn't one. */
function positionsIn(field, options) {
  const found = field.split(/[/&]/).map(p => options.find(o => o.toLowerCase() === p.trim().toLowerCase()));
  return found.length && found.every(Boolean) ? [...new Set(found)] : null;
}

/** Returns [{ firstName, lastName, jersey, positions }]. */
export function parseRoster(text, positionOptions = []) {
  let columns = null;
  const players = [];
  for (const raw of (text || "").split(/\r?\n/)) {
    // Bullets and list numbers ("1. Sam") aren't part of a name.
    const line = raw.replace(/^\s*(?:[-*•]\s+|\d{1,3}[.)]\s+)/, "");
    if (!line.trim()) continue;
    const tabbed = line.includes("\t");
    const fields = line.split(tabbed ? "\t" : /[,;]/).map(clean);
    if (!players.length && !columns && fields.filter(Boolean).every(f => HEADER[f.toLowerCase()])) {
      columns = fields.map(f => HEADER[f.toLowerCase()] || "");
      continue;
    }
    const p = { firstName: "", lastName: "", jersey: "", positions: [] };
    const names = [];
    fields.forEach((f, i) => {
      if (!f) return;
      const column = columns && columns[i];
      if (column === "first") { p.firstName = f; return; }
      if (column === "last") { p.lastName = f; return; }
      if (isNumber(f) && !p.jersey) { p.jersey = f.replace("#", ""); return; }
      const pos = positionsIn(f, positionOptions);
      if (pos && (column === "pos" || names.length || p.firstName || p.lastName)) { p.positions = pos; return; }
      if (column === "jersey" || column === "pos") return;
      names.push(f);
    });
    if (!p.firstName && !p.lastName && names.length) {
      // A number beside the name with no comma: "12 Sam Lee", "Sam Lee #12".
      const parts = words(names[0]);
      if (!p.jersey && parts.length > 1) {
        if (isNumber(parts[0])) p.jersey = parts.shift().replace("#", "");
        else if (isNumber(parts[parts.length - 1])) p.jersey = parts.pop().replace("#", "");
      }
      // "Lee, Sam" is last name first; spreadsheet columns are first name first.
      if (names.length > 1) {
        const one = parts.join(" ");
        [p.firstName, p.lastName] = tabbed || !/,\s/.test(line) ? [one, names[1]] : [names[1], one];
      } else { p.firstName = parts[0] || ""; p.lastName = parts.slice(1).join(" "); }
    }
    if (!p.firstName) { p.firstName = p.lastName; p.lastName = ""; }
    if (/[a-z\u00c0-\uffff]/i.test(p.firstName)) players.push(p);
  }
  return players;
}

const key = p => ((p.firstName || "") + " " + (p.lastName || "")).trim().toLowerCase();
/** Marks players already on the team, or repeated in the paste. */
export function markDuplicates(players, existing) {
  const seen = new Set((existing || []).map(key));
  return players.map(p => { const k = key(p), duplicate = seen.has(k); seen.add(k); return { ...p, duplicate }; });
}
