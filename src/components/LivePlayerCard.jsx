import React, { useEffect, useState } from "react";
import { fetchPlayerNotes } from "../supabase.js";
import { noteAuthorName } from "../noteAuthor.js";

// A player's development card during a live practice. What they're working on
// for the drill's own skills comes first; the rest is behind Show More. When
// the drill has no skill tags there's nothing to put first, so it all shows.
// `skills`: [{categoryId, category, names}] for the drill or station.
export default function LivePlayerCard({ player, team, data, drillName, skills, drillNote, moves, onMove, onClose }) {
  const [notes, setNotes] = useState(null);
  const [more, setMore] = useState(false);
  useEffect(() => {
    let gone = false;
    fetchPlayerNotes(player.id).then(r => { if (!gone) setNotes(r.notes); });
    return () => { gone = true; };
  }, [player.id]);

  const areas = (player.focusAreas || []).filter(a => a.note);
  const mine = new Set(skills.map(s => s.categoryId));
  // A coach who can't read another coach's private drill doesn't have its
  // tags; the server still says which of the player's notes it's about.
  const lead = !skills.length && drillNote;
  const leadNotes = new Set(lead ? drillNote.split(" · ") : []);
  const others = areas.filter(a => !mine.has(a.categoryId) && !leadNotes.has(a.note));
  const categoryName = id => ((data.skillCategories || []).find(c => c.id === id) || {}).name || "";
  const open = more || (skills.length === 0 && !lead);
  const counts = [others.length ? others.length + " more skill" + (others.length === 1 ? "" : "s") : "", notes && notes.length ? notes.length + " note" + (notes.length === 1 ? "" : "s") : ""].filter(Boolean);
  const box = { marginBottom: 8, padding: "10px 12px", background: "var(--surface-soft)", borderRadius: "var(--radius-md)" };

  return (<div className="movly" onClick={onClose}>
    <div className="modal" role="dialog" aria-label={player.firstName + "'s player card"} onClick={e => e.stopPropagation()}>
      <div className="mhandle" />
      <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 10, marginBottom: 14 }}>
        <div>
          <div style={{ fontFamily: "Barlow Condensed,sans-serif", fontSize: 24, fontWeight: 900 }}>{player.firstName} {player.lastName}</div>
          <div style={{ fontSize: 14, color: "var(--text-dim)" }}>{[player.jersey && "#" + player.jersey, ...(player.positions || [])].filter(Boolean).join(" · ")}</div>
        </div>
        <button className="btn ghost bxs" onClick={onClose}>Close</button>
      </div>

      {skills.length > 0 && <div style={{ marginBottom: 14 }}>
        <div className="clbl mb8">Working on in {drillName || "this drill"}</div>
        {skills.map(s => {
          const area = areas.find(a => a.categoryId === s.categoryId);
          return (<div key={s.categoryId} style={{ ...box, ...(area ? { background: "var(--field-tint)", border: "1.5px solid var(--field-tint-border)" } : {}) }}>
            <div style={{ fontSize: 13, color: "var(--text-dim)" }}><b style={{ color: "var(--field)" }}>{s.category}</b> {s.names.join(", ")}</div>
            <div style={area ? { fontSize: 18, fontWeight: 600, lineHeight: 1.4, marginTop: 2, color: "var(--ink)" } : { fontSize: 14, marginTop: 2, color: "var(--text-dim)" }}>{area ? area.note : "Nothing written yet."}</div>
          </div>);
        })}
      </div>}

      {lead && <div style={{ marginBottom: 14 }}>
        <div className="clbl mb8">Working on in {drillName || "this drill"}</div>
        <div style={{ ...box, background: "var(--field-tint)", border: "1.5px solid var(--field-tint-border)", fontSize: 18, fontWeight: 600, lineHeight: 1.4, color: "var(--ink)" }}>{drillNote}</div>
      </div>}

      {moves && moves.length > 0 && <div style={{ marginBottom: 14 }}>
        <div className="clbl mb8">Move to another station</div>
        <div style={{ display: "flex", flexWrap: "wrap", gap: 6 }}>
          {moves.map(m => <button key={m.index} type="button" className="btn outline bsm" onClick={() => onMove(m.index)}>{(m.index + 1) + ". " + m.name}</button>)}
        </div>
      </div>}

      {!open && <button type="button" className="btn ghost bmd bfull" onClick={() => setMore(true)}>{"Show More" + (counts.length ? ": " + counts.join(", ") : "")}</button>}
      {open && <div>
        <div className="clbl mb8">{skills.length || lead ? "Also working on" : "Player Focus"}</div>
        {!others.length && <div style={{ fontSize: 14, color: "var(--text-dim)", marginBottom: 14 }}>{skills.length || lead ? "Nothing else written yet." : "No focus areas added yet."}</div>}
        {others.map(a => (<div key={a.id} style={box}>
          <div style={{ fontSize: 13, fontWeight: 700, color: "var(--text-dim)" }}>{categoryName(a.categoryId)}</div>
          <div style={{ fontSize: 15, lineHeight: 1.5, marginTop: 2 }}>{a.note}</div>
        </div>))}
        {player.notes && <div>
          <div className="clbl mb8" style={{ marginTop: 14 }}>General Notes</div>
          <div style={{ ...box, fontSize: 15, lineHeight: 1.5 }}>{player.notes}</div>
        </div>}
        {notes && notes.length > 0 && <div>
          <div className="clbl mb8" style={{ marginTop: 14 }}>Practice Notes</div>
          {notes.slice(0, 10).map(n => (<div key={n.id} style={box}>
            <div style={{ fontSize: 13, color: "var(--text-dim)", marginBottom: 2 }}>{noteAuthorName(n, team)} · {new Date(n.createdAt).toLocaleDateString(undefined, { month: "short", day: "numeric" })}</div>
            <div style={{ fontSize: 15 }}>{n.text}</div>
          </div>))}
        </div>}
      </div>}
    </div>
  </div>);
}
