import React, { useState, useEffect, useRef } from "react";
import { fetchPlannedAbsences, fetchPlannedPartials, createPlannedAbsence, deletePlannedAbsence, setPlannedAttendance } from "../supabase.js";
import { localDateStr, myTeamRole } from "../constants.js";

// Real gap found live: a multi-team coach/director hit one long flat player
// list across every team with no way to narrow it down. Added a team-first
// step ahead of "player" (skipped entirely for a single-team coach, or when
// presetPlayer already supplies both) -- teams sorted head-coach-first,
// then assistant-coach, then whatever's left (a director's oversight-only
// teams) in alphabetical order.
const roleRank = (t, coachId) => {
  const role = myTeamRole(t, coachId);
  if (role === "Head Coach") return 0;
  if (role === "Assistant Coach") return 1;
  return 2;
};

const CHOICES = [["coming", "Coming"], ["late", "Late"], ["early", "Leaves early"], ["out", "Out"]];
const ON = { coming: ["var(--field)", "#fff"], late: ["#B45309", "#fff"], early: ["#B45309", "#fff"], out: ["var(--danger)", "#fff"] };

function StatusRow({ name, sub, value, canPart, onPick }) {
  const choices = canPart ? CHOICES : CHOICES.filter(([k]) => k === "coming" || k === "out");
  return (<div className="li" style={{ marginBottom: 6, display: "block", padding: "10px 12px" }}>
    <div style={{ display: "flex", flexWrap: "wrap", alignItems: "center", gap: 8 }}>
      <div style={{ flex: "1 1 130px", minWidth: 0 }}><div className="lin">{name}</div>{sub && <div className="limt">{sub}</div>}</div>
      <div className="segtrack" role="radiogroup" aria-label={name} style={{ flex: "1 1 270px" }}>
        {choices.map(([k, label]) => {
          const on = value === k;
          return (<button key={k} type="button" role="radio" aria-checked={on} className={"seg2" + (on ? " on" : "")}
            style={{ minHeight: 40, whiteSpace: "nowrap", ...(on ? { background: ON[k][0], color: ON[k][1] } : {}) }} onClick={() => onPick(k)}>{label}</button>);
        })}
      </div>
    </div>
  </div>);
}

// Two entry shapes (§7): a fixed practice picking which roster players are
// out ("Who's out?" from PracticeDetail), or a player picking which of
// their upcoming practices they're out for ("Mark out for..."/Home quick
// action) -- presetPlayer skips straight to the practice-picking step.
export default function AbsencePicker({ data, coachId, mode, practice, team, presetPlayer, onClose }) {
  const todayStr = localDateStr();
  const sortedTeams = [...(data.teams || [])].sort((a, b) => {
    const ra = roleRank(a, coachId), rb = roleRank(b, coachId);
    return ra !== rb ? ra - rb : (a.name || "").localeCompare(b.name || "");
  });
  const needsTeamStep = !presetPlayer && mode === "pickPlayerThenPractices" && sortedTeams.length > 1;
  const [step, setStep] = useState(presetPlayer ? "practices" : (needsTeamStep ? "team" : "player"));
  const [teamFilter, setTeamFilter] = useState(null);
  const [player, setPlayer] = useState(presetPlayer || null);
  // Status by player (one practice) or by practice (one player); a missing
  // entry means coming. `was` is what's saved, so Save sends only changes.
  const [statuses, setStatuses] = useState({});
  const [was, setWas] = useState({});
  const [canPart, setCanPart] = useState(false);
  const [saving, setSaving] = useState(false);
  const [loaded, setLoaded] = useState(false);
  const [saveError, setSaveError] = useState("");

  const allPlayers = (data.teams || [])
    .filter(t => !teamFilter || t.id === teamFilter)
    .flatMap(t => t.players.map(p => ({ ...p, teamId: t.id, teamName: t.name })));
  // Was capped to a 14-day window -- real gap found live: a coach marking a
  // player out further ahead than that had no way to do it. Any scheduled,
  // non-cancelled practice for the player's team is a valid candidate now.
  const candidatePractices = player
    ? (data.practices || []).filter(p => p.teamId === player.teamId && p.date >= todayStr && p.status !== "cancelled").sort((a, b) => a.date.localeCompare(b.date))
    : [];

  const byPractice = mode === "pickPlayerThenPractices";
  useEffect(() => {
    const ids = byPractice ? (player && step === "practices" ? candidatePractices.map(p => p.id) : null) : (practice ? [practice.id] : null);
    if (!ids) return;
    let stale = false;
    Promise.all([fetchPlannedAbsences(ids), fetchPlannedPartials(ids)]).then(([outs, parts]) => {
      if (stale) return;
      const found = {};
      const put = (r, status) => { if (!byPractice) found[r.player_id] = status; else if (r.player_id === player.id) found[r.practice_id] = status; };
      (parts || []).forEach(r => put(r, r.kind));
      outs.forEach(r => put(r, "out"));
      setStatuses(found); setWas(found); setCanPart(parts !== null); setLoaded(true);
    });
    return () => { stale = true; };
  }, [mode, practice && practice.id, player && player.id, step]);

  const pick = (id, status) => setStatuses(s => ({ ...s, [id]: status }));

  const savingRef = useRef(false);
  const save = async () => {
    if (savingRef.current) return;
    savingRef.current = true;
    setSaving(true);
    setSaveError("");
    let failed = false;
    const changes = Object.entries(statuses).filter(([id, s]) => s !== (was[id] || "coming"))
      .map(([id, status]) => ({ practice_id: byPractice ? id : practice.id, player_id: byPractice ? player.id : id, status }));
    if (canPart) {
      const res = await setPlannedAttendance(changes);
      failed = !!(res && res.error);
    } else {
      for (const c of changes) {
        const res = c.status === "out" ? await createPlannedAbsence(c.practice_id, c.player_id, coachId, null) : await deletePlannedAbsence(c.practice_id, c.player_id);
        if (res && res.error) { failed = true; break; }
      }
    }
    setSaving(false);
    savingRef.current = false;
    if (failed) { setSaveError("Couldn't save. Please try again."); return; }
    onClose();
  };

  const timeLbl = p => { if (!p.startTime) return ""; const [h, m] = p.startTime.split(":").map(Number); return (h % 12 || 12) + ":" + (m < 10 ? "0" + m : m) + (h >= 12 ? " PM" : " AM"); };
  const dayLbl = ds => new Date(ds + "T12:00:00").toLocaleDateString("en-US", { weekday: "short", month: "short", day: "numeric" });

  return (<div className="movly" onClick={e => { if (e.target === e.currentTarget) onClose(); }}>
    <div className="modal">
      {mode === "pickPlayerThenPractices" && step === "team" && <div>
        <div style={{ fontFamily: "Barlow Condensed,sans-serif", fontSize: 20, fontWeight: 900, marginBottom: 12 }}>Who's out?</div>
        <div style={{ fontSize: 13, color: "var(--text-dim)", marginBottom: 12 }}>Which team?</div>
        <div style={{ maxHeight: 320, overflowY: "auto" }}>
          {sortedTeams.map(t => (<div key={t.id} className="li" style={{ marginBottom: 6, cursor: "pointer" }} onClick={() => { setTeamFilter(t.id); setStep("player"); }}>
            <div className="lim"><div className="lin">{t.name}</div><div className="limt">{myTeamRole(t, coachId) || "Director"}</div></div>
            <span style={{ color: "var(--text-dim)", fontSize: 18 }}>&#8250;</span>
          </div>))}
        </div>
        <button className="btn ghost bmd bfull" style={{ marginTop: 12 }} onClick={onClose}>Cancel</button>
      </div>}

      {mode === "pickPlayerThenPractices" && step === "player" && <div>
        <div style={{ fontFamily: "Barlow Condensed,sans-serif", fontSize: 20, fontWeight: 900, marginBottom: 12 }}>Who's out?</div>
        {allPlayers.length === 0 && <div style={{ fontSize: 13, color: "var(--text-dim)", marginBottom: 12 }}>No players yet.</div>}
        <div style={{ maxHeight: 320, overflowY: "auto" }}>
          {allPlayers.map(p => (<div key={p.id} className="li" style={{ marginBottom: 6, cursor: "pointer" }} onClick={() => { setPlayer(p); setStep("practices"); setLoaded(false); }}>
            <div className="lim"><div className="lin">{p.firstName} {p.lastName}</div><div className="limt">{p.teamName}</div></div>
            <span style={{ color: "var(--text-dim)", fontSize: 18 }}>&#8250;</span>
          </div>))}
        </div>
        <div className="brow" style={{ marginTop: 12 }}>
          {needsTeamStep && <button className="btn ghost bsm" onClick={() => { setTeamFilter(null); setStep("team"); }}>Back</button>}
          <button className="btn ghost bmd" style={{ flex: 1 }} onClick={onClose}>Cancel</button>
        </div>
      </div>}

      {mode === "pickPlayerThenPractices" && step === "practices" && <div>
        <div style={{ fontFamily: "Barlow Condensed,sans-serif", fontSize: 20, fontWeight: 900, marginBottom: 4 }}>Out, late or leaving early</div>
        {player && <div style={{ fontSize: 13, color: "var(--text-dim)", marginBottom: 12 }}>{player.firstName} {player.lastName}</div>}
        {candidatePractices.length === 0 && <div style={{ fontSize: 13, color: "var(--text-dim)", marginBottom: 12 }}>No upcoming practices scheduled.</div>}
        <div style={{ maxHeight: "min(60vh, 560px)", overflowY: "auto" }}>
          {candidatePractices.map(p => (<StatusRow key={p.id} name={dayLbl(p.date)} sub={timeLbl(p)} value={statuses[p.id] || "coming"} canPart={canPart} onPick={v => pick(p.id, v)} />))}
        </div>
        {saveError && <div style={{ fontSize: 13, color: "var(--danger)", marginTop: 4 }}>{saveError}</div>}
        <div className="brow" style={{ marginTop: 12 }}>
          {!presetPlayer && <button className="btn ghost bsm" onClick={() => setStep("player")}>Back</button>}
          <button className="btn primary bsm" style={{ flex: 1 }} onClick={save} disabled={saving || !loaded}>{saving ? "Saving..." : "Save"}</button>
        </div>
      </div>}

      {mode === "pickPlayersForPractice" && <div>
        <div style={{ fontFamily: "Barlow Condensed,sans-serif", fontSize: 20, fontWeight: 900, marginBottom: 12 }}>Who's out?</div>
        {(!team || team.players.length === 0) && <div style={{ fontSize: 13, color: "var(--text-dim)", marginBottom: 12 }}>No players on this team.</div>}
        <div style={{ maxHeight: "min(60vh, 560px)", overflowY: "auto" }}>
          {team && team.players.map(p => (<StatusRow key={p.id} name={p.firstName + " " + p.lastName} value={statuses[p.id] || "coming"} canPart={canPart} onPick={v => pick(p.id, v)} />))}
        </div>
        {saveError && <div style={{ fontSize: 13, color: "var(--danger)", marginTop: 4 }}>{saveError}</div>}
        <div className="brow" style={{ marginTop: 12 }}>
          <button className="btn ghost bsm" onClick={onClose}>Cancel</button>
          <button className="btn primary bsm" style={{ flex: 1 }} onClick={save} disabled={saving || !loaded}>{saving ? "Saving..." : "Save"}</button>
        </div>
      </div>}
    </div>
  </div>);
}
