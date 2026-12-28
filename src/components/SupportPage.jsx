import React from "react";
import { LegalLayout } from "./LegalPages.jsx";

// /support: where the App Store listing and both apps send people for help.
const CONTACT_EMAIL = "contact@runofpractice.com";
const link = { color: "var(--field)", fontWeight: 600 };

const FIXES = [
  { q: "The sign-in code didn't arrive", a: "Check your spam or junk folder, and that the address is spelled right. Codes come from Run of Practice and work for a short time, so ask for a new one if it's been a while." },
  { q: "The timer is silent", a: "Turn on sound with the speaker button on the live screen, check that your phone isn't on silent, and turn the volume up. On the website, keep the screen on during practice." },
  { q: "The screen says there's no signal", a: "In the iPhone app, keep going: the timer and Next work without signal, and other coaches catch up when you're back online. On the website, your last tap is sent once the connection returns." },
  { q: "A helper's link doesn't open", a: "Live practice links stop working within a day. Open the practice and share a new one." },
  { q: "An assistant can't change the plan", a: "Only the head coach can edit a practice, unless they share practice planning. On the team's Coaches list, open the coach's menu and choose Permissions." },
];

export default function SupportPage() {
  return (<LegalLayout title="Support" updated={null}>
    <p style={{ marginTop: 0 }}>Email <a style={link} href={"mailto:" + CONTACT_EMAIL}>{CONTACT_EMAIL}</a> and we'll get back to you. It helps to say which team and practice it's about, and whether you're on the website or the iPhone app.</p>
    <h2 style={{ fontFamily: "Barlow Condensed,sans-serif", fontSize: 22, fontWeight: 900, margin: "28px 0 4px", color: "var(--ink)" }}>Quick fixes</h2>
    {FIXES.map(f => (<div key={f.q} style={{ padding: "14px 0", borderBottom: "1px solid var(--border)" }}>
      <div style={{ fontWeight: 700, color: "var(--ink)", marginBottom: 4 }}>{f.q}</div>{f.a}
    </div>))}
    <p style={{ marginTop: 24 }}>More answers are in the <a style={link} href="/faq">FAQs</a>. For your data and account, see the <a style={link} href="/privacy">Privacy Policy</a>. To delete your account, go to Settings, then Account, then Delete Account.</p>
  </LegalLayout>);
}
