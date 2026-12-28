import React, { useState } from "react";
import { POSITIONS_BY_SPORT } from "../constants.js";
import { parseRoster, markDuplicates, ROSTER_PASTE_MAX } from "../roster.js";
import { createPlayers } from "../supabase.js";

// Add a whole roster at once: paste, check what was read, save. All the
// players go in with one request, so it's everyone or no one.
export default function PasteRoster({ team, onClose, onSaved }) {
  const [text, setText] = useState("");
  const [swap, setSwap] = useState(false);
  const [skipped, setSkipped] = useState({});
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const read = parseRoster(text, POSITIONS_BY_SPORT[team.sport] || []).map(p => swap && p.lastName ? { ...p, firstName: p.lastName, lastName: p.firstName } : p);
  const rows = markDuplicates(read, team.players);
  const adding = rows.filter((p, i) => !p.duplicate && !skipped[i]);
  const tooMany = adding.length > ROSTER_PASTE_MAX;
  const save = async () => {
    if (saving || !adding.length || tooMany) return;
    setSaving(true); setError("");
    const { error: failed } = await createPlayers(team.id, adding);
    if (failed) { setError("Couldn't add them. Nothing was saved, so you can try again."); setSaving(false); return; }
    await onSaved(adding.length);
  };
  return (<div className="movly" onClick={e => { if (e.target === e.currentTarget && !saving) onClose(); }}>
    <div className="modal" role="dialog" aria-label="Paste a roster">
      <div className="mhandle" />
      <div className="mtitle">Paste a Roster</div>
      <div className="fld"><label className="lbl" htmlFor="roster-paste">One player on each line</label>
        <textarea id="roster-paste" className="ta" rows={6} autoFocus value={text} onChange={e => { setText(e.target.value); setSkipped({}); }} placeholder={"Sam Lee, 12\nAva Cruz, 7\nMo Diaz"} />
        <div style={{ fontSize: 12, color: "var(--text-dim)", marginTop: 4 }}>Type it, or copy from a spreadsheet or email. Numbers and positions are optional.</div>
      </div>
      {rows.length > 0 && <div style={{ marginBottom: 12 }}>
        <div className="row" style={{ justifyContent: "space-between", marginBottom: 6 }}>
          <span className="lbl" style={{ marginBottom: 0 }}>{adding.length} to add</span>
          <button type="button" className="btn ghost bxs" onClick={() => setSwap(s => !s)}>Swap first and last names</button>
        </div>
        <div style={{ maxHeight: 260, overflowY: "auto", border: "1px solid var(--border)", borderRadius: "var(--radius-lg)" }}>
          {rows.map((p, i) => { const off = p.duplicate || skipped[i]; return (<div key={i} style={{ display: "flex", alignItems: "center", gap: 10, padding: "8px 12px", borderBottom: "1px solid var(--surface-soft)" }}>
            <span style={{ flex: 1, minWidth: 0, fontSize: 14, fontWeight: 600, color: off ? "var(--text-dim)" : "var(--ink)", textDecoration: off ? "line-through" : "none" }}>{p.jersey ? "#" + p.jersey + " " : ""}{p.firstName} {p.lastName}{p.positions.length ? " · " + p.positions.join("/") : ""}</span>
            {p.duplicate ? <span style={{ fontSize: 12, color: "var(--text-dim)" }}>Already added</span>
              : <button type="button" className="btn ghost bxs" onClick={() => setSkipped(s => ({ ...s, [i]: !s[i] }))}>{skipped[i] ? "Add back" : "Leave out"}</button>}
          </div>); })}
        </div>
      </div>}
      {tooMany && <div style={{ fontSize: 13, color: "var(--danger)", marginBottom: 10 }}>That's more than {ROSTER_PASTE_MAX} players. Add them in smaller groups.</div>}
      {error && <div role="alert" style={{ fontSize: 13, color: "var(--danger)", marginBottom: 10 }}>{error}</div>}
      <div className="brow"><button className="btn ghost bmd" onClick={onClose} disabled={saving}>Cancel</button><button className={"btn primary bmd" + (saving ? " btn-working" : "")} style={{ flex: 1 }} onClick={save} disabled={saving || !adding.length || tooMany} aria-busy={saving}>{saving ? "Adding..." : adding.length ? `Add ${adding.length} ${adding.length === 1 ? "Player" : "Players"}` : "Add Players"}</button></div>
    </div>
  </div>);
}
