import React, { useState, useEffect, useRef } from "react";
import { fmt } from "../constants.js";
import { startersFor, sampleSteps, STARTER_SPORTS } from "../starters.js";

// A practice to try, at /sample: the live screen's flow with a ready-made
// plan and made-up players. It runs entirely on this page, so it needs no
// account and nothing about it is saved.

export const SAMPLE_DONE_KEY = "rop_sample_practice_seen";
export function sampleSeen() { try { return !!localStorage.getItem(SAMPLE_DONE_KEY); } catch { return false; } }

const PLAYERS = ["Alex R.", "Bailey T.", "Casey M.", "Drew S.", "Emery L.", "Finley K.", "Gray P.", "Harper D.", "Indy W.", "Jordan B.", "Kai N.", "Logan F."];
const groupOf = (n, g) => PLAYERS.filter((_, i) => i % n === g);
/** Who is at station i in this round (same rule as the live screen). */
const playersAt = (stations, i, round) => groupOf(stations, (((i - round) % stations) + stations) % stations);

function Chips({ names }) {
  return <div style={{ display: "flex", flexWrap: "wrap", gap: 6, marginTop: 8 }}>{names.map(n => <span key={n} style={{ padding: "5px 11px", borderRadius: 20, border: "1.5px solid var(--field-tint-border)", background: "var(--field-tint)", fontSize: 13, fontWeight: 600 }}>{n}</span>)}</div>;
}

function Text({ drill }) {
  return (<>
    {drill.coachingPoints && <div className="cc-focus"><div className="cc-focus-lbl">Coaching Focus</div><div className="cc-focus-txt">{drill.coachingPoints}</div></div>}
    {drill.description && <div style={{ fontSize: 15, lineHeight: 1.6, color: "var(--ink-soft)" }}>{drill.description}</div>}
  </>);
}

export default function SamplePractice({ sport: startSport, signedIn, onDone, onStart }) {
  const [sport, setSport] = useState(STARTER_SPORTS.includes(startSport) ? startSport : "Basketball");
  const starter = startersFor(sport)[0];
  const steps = sampleSteps(starter);
  const [step, setStep] = useState(0);
  const [elapsed, setElapsed] = useState(0);
  const [paused, setPaused] = useState(false);
  const last = useRef(0);
  const ended = step >= steps.length;
  const cur = steps[Math.min(step, steps.length - 1)];
  const act = starter.activities[cur.act];
  const left = Math.ceil(cur.seconds - elapsed);

  useEffect(() => { try { localStorage.setItem(SAMPLE_DONE_KEY, "1"); } catch { /* private mode */ } }, []);
  useEffect(() => {
    if (paused || ended) return;
    last.current = Date.now();
    const t = setInterval(() => { const now = Date.now(); const d = (now - last.current) / 1000; last.current = now; setElapsed(e => e + d); }, 250);
    return () => clearInterval(t);
  }, [paused, ended, step]);
  const go = n => { setStep(Math.max(0, n)); setElapsed(0); setPaused(false); };
  // A transition moves on by itself, like the real one.
  useEffect(() => { if (cur.timed && !ended && left <= 0) go(step + 1); });

  const name = cur.kind === "transition" ? "Rotate" : act.name;
  const label = cur.kind === "intro" ? "Get everyone to their station" : cur.kind === "transition" ? "Transition" : cur.kind === "stations" ? `Rotation ${cur.rotation + 1} of ${act.stations.length}` : `Activity ${cur.act + 1} of ${starter.activities.length}`;
  const next = steps[step + 1];
  const nextLabel = !next ? "End Practice" : next.kind === "transition" ? "Rotate" : "Next";
  const upNext = starter.activities.slice(cur.act + 1, cur.act + 4);

  return (<div style={{ background: "var(--canvas)", minHeight: "100dvh", color: "var(--ink)" }}>
    <div style={{ maxWidth: 720, margin: "0 auto", display: "flex", flexDirection: "column", minHeight: "100dvh", background: "var(--surface)" }}>
      <div style={{ background: "var(--ink)", color: "#fff", padding: "12px 14px", display: "flex", alignItems: "center", gap: 10, flexWrap: "wrap" }}>
        <button className="btn ghost bsm" style={{ color: "#fff", background: "rgba(255,255,255,.1)", borderColor: "transparent" }} onClick={onDone}>Close</button>
        <div style={{ flex: 1, minWidth: 150, fontSize: 13, lineHeight: 1.4 }}><strong>Sample practice.</strong> Made-up players, nothing is saved.</div>
        <select className="sel" aria-label="Sport" style={{ width: "auto" }} value={sport} onChange={e => { setSport(e.target.value); go(0); }}>{STARTER_SPORTS.map(s => <option key={s}>{s}</option>)}</select>
      </div>
      {ended ? (<div className="cc-end">
        <div style={{ fontFamily: "Barlow Condensed,sans-serif", fontSize: 34, fontWeight: 900, marginBottom: 8 }}>That's a full practice</div>
        <div style={{ fontSize: 15, color: "var(--text-muted)", lineHeight: 1.6, maxWidth: 420, marginBottom: 20 }}>With your own team, your assistants see the same screen on their phones, groups come from who showed up, and the practice is saved so you can see where the time went.</div>
        <button className="btn primary blg" onClick={onStart}>{signedIn ? "Plan Your Own" : "Try It Free"}</button>
        <button className="btn ghost bmd mt10" onClick={() => go(0)}>Run it again</button>
      </div>) : (<>
        <div className="cc-header">
          <div className="clbl" style={{ marginBottom: 0, color: cur.timed ? "var(--caution)" : "var(--field)" }}>{label}</div>
          <div className="cc-act-name">{name}</div>
        </div>
        <div className="cc-timer-row">
          <div className={"cc-timer" + (left < 0 ? " over" : "")} role="timer">{fmt(left)}</div>
          <div style={{ display: "flex", gap: 6, marginLeft: "auto" }}>
            <button className="btn ghost bsm" onClick={() => setElapsed(e => e - 60)}>+1 min</button>
            <button className="btn ghost bsm" onClick={() => setPaused(p => !p)}>{paused ? "Resume" : "Pause"}</button>
          </div>
        </div>
        <div className="cc-prog"><div className={"cc-prog-bar" + (left < 0 ? " over" : "")} style={{ width: Math.min(100, Math.max(0, elapsed / cur.seconds * 100)) + "%" }} /></div>
        <div className="cc-body" style={{ paddingTop: 12 }}>
          {act.type === "station_block" ? act.stations.map((s, i) => {
            const round = cur.rotation || 0;
            return (<div key={s.name} className="cc-st-card">
              <div className="clbl" style={{ marginBottom: 0, color: "var(--field)" }}>Station {i + 1}</div>
              <div className="cc-st-name">{s.name}</div>
              {cur.kind !== "transition" && s.coachingPoints && <div className="cc-st-detail">{s.coachingPoints}</div>}
              {cur.kind === "transition" && <div className="cc-trans-to">Coming here next</div>}
              <Chips names={playersAt(act.stations.length, i, round)} />
            </div>);
          }) : act.type === "checklist" ? act.items.map(t => <label key={act.name + t} style={{ display: "flex", gap: 10, fontSize: 16, padding: "6px 0" }}><input type="checkbox" />{t}</label>)
            : (<><Text drill={act} />{act.grouping !== "whole" && Array.from({ length: act.grouping === "partners" ? 6 : act.numGroups || 2 }, (_, g, n = act.grouping === "partners" ? 6 : act.numGroups || 2) => (<div key={g} className="cc-st-card"><div className="clbl" style={{ marginBottom: 0 }}>{act.grouping === "partners" ? "Pair" : "Group"} {g + 1}</div><Chips names={groupOf(n, g)} /></div>))}</>)}
          {upNext.length > 0 && <div><div className="cc-queue-hdr"><span className="cc-queue-hdr-label">Up next</span><span className="cc-queue-hdr-line" /></div>
            <div className="cc-queue">{upNext.map((a, i) => <div key={i} className="cc-queue-item"><span style={{ fontWeight: 600 }}>{a.name}</span><span style={{ fontSize: 13, color: "var(--text-dim)" }}>{a.minutes || a.stations.length * a.stationMinutes + (a.stations.length - 1) * a.transitionMinutes} min</span></div>)}</div></div>}
        </div>
        <div className="cc-controls" style={{ position: "sticky", bottom: 0, background: "var(--surface)", borderTop: "1px solid var(--border)", padding: "10px 14px calc(10px + env(safe-area-inset-bottom))" }}>
          <button className="btn ghost blg" style={{ flex: 1 }} disabled={step === 0} onClick={() => go(step - 1)}>Back</button>
          <button className="btn primary blg" style={{ flex: 2 }} onClick={() => go(step + 1)}>{nextLabel}</button>
        </div>
      </>)}
    </div>
  </div>);
}
