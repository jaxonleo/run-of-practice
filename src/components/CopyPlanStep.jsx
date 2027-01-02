import React, { useState } from "react";
import { sumMins } from "../constants.js";

const nameOf = a => a.name || a.activityName || (a.type === "station_block" ? "Stations" : a.type === "scrimmage" ? "Scrimmage" : "Activity");

// Copying a plan, one step before it lands: everything starts ticked, and a
// coach leaves behind what they don't want.
export default function CopyPlanStep({ title, activities, onCopy, onBack, onCancel }) {
  const [on, setOn] = useState(() => activities.map(() => true));
  const picked = activities.filter((a, i) => on[i]);
  const all = picked.length === activities.length, none = picked.length === 0;
  const drills = picked.every(a => a.type === "activity"), one = picked.length === 1;
  const count = picked.length + " " + (drills ? (one ? "drill" : "drills") : (one ? "activity" : "activities"));
  return (<div>
    <div style={{ fontFamily: "Barlow Condensed,sans-serif", fontSize: 20, fontWeight: 900 }}>{title}</div>
    <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", marginBottom: 8 }}>
      <div style={{ fontSize: 13, color: "var(--text-dim)" }}>{picked.length} of {activities.length} selected · {sumMins(picked)} min</div>
      <button type="button" className="btn ghost bsm" onClick={() => setOn(activities.map(() => !all))}>{all ? "Select none" : "Select all"}</button>
    </div>
    <div style={{ maxHeight: "50vh", overflowY: "auto" }}>
      {activities.map((a, i) => (<label key={a.id || i} className="li" style={{ marginBottom: 6, cursor: "pointer", opacity: on[i] ? 1 : 0.6 }}>
        <input type="checkbox" checked={on[i]} onChange={() => setOn(p => p.map((v, n) => n === i ? !v : v))} style={{ width: 20, height: 20, accentColor: "var(--field)", marginRight: 10, flexShrink: 0 }} />
        <div className="lim"><div className="lin">{nameOf(a)}</div>
          {a.type === "station_block" && <div className="limt">{(a.stations || []).map(s => s.name || s.activityName).filter(Boolean).join(" · ")}</div>}</div>
        <span style={{ fontSize: 13, color: "var(--text-dim)", flexShrink: 0 }}>{sumMins([a])} min</span>
      </label>))}
    </div>
    <button className="btn primary bmd bfull mt10" disabled={none} onClick={() => onCopy(picked, all)}>{none ? "Nothing selected" : all ? "Copy all" : "Copy " + count}</button>
    <div className="brow" style={{ marginTop: 8 }}>
      <button className="btn ghost bmd" style={{ flex: 1 }} onClick={onBack}>Back</button>
      <button className="btn ghost bmd" style={{ flex: 1 }} onClick={onCancel}>Cancel</button>
    </div>
  </div>);
}
