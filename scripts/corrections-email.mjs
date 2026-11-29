// Daily corrections email. Run by .github/workflows/corrections-email.yml.
// Asks Supabase who finished their corrections since the last email (apc_digest), then sends one
// summary through Resend. Needs three GitHub secrets: CORRECTIONS_EMAIL_KEY, RESEND_API_KEY, TEACHER_EMAIL.

const SUPABASE_URL = "https://hfanndrvacddqvrvgmqe.supabase.co";
const SUPABASE_KEY = "sb_publishable_VElC8kqy_TL2yWPz7O33iQ_vQQaifXQ";   // the same public key the website uses
const SEND_HOUR = 16;                                                     // 4 PM in New York

const { CORRECTIONS_EMAIL_KEY, RESEND_API_KEY, TEACHER_EMAIL, DASHBOARD_URL } = process.env;
const manual = process.env.MANUAL_RUN === "true";

function fail(msg) { console.error(msg); process.exit(1); }
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

const nyHour = +new Intl.DateTimeFormat("en-US", { hour: "numeric", hourCycle: "h23", timeZone: "America/New_York" }).format(new Date());
if (!manual && nyHour !== SEND_HOUR) { console.log(`It's ${nyHour}:00 in New York, not ${SEND_HOUR}:00. Nothing to do.`); process.exit(0); }

const missing = ["CORRECTIONS_EMAIL_KEY", "RESEND_API_KEY", "TEACHER_EMAIL"].filter(k => !process.env[k]);
if (missing.length) fail(`Missing GitHub secret(s): ${missing.join(", ")}. Add them under Settings → Secrets and variables → Actions.`);

const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/apc_digest`, {
  method: "POST", headers: { apikey: SUPABASE_KEY, "Content-Type": "application/json" },
  body: JSON.stringify({ p_secret: CORRECTIONS_EMAIL_KEY }) });
const data = await r.json().catch(() => null);
if (!r.ok) fail(`Supabase said: ${(data && (data.message || data.error)) || r.status}. If it says "Bad email key", make a new key on the dashboard and update the CORRECTIONS_EMAIL_KEY secret.`);

const { finished = [], retrying = [] } = data;
if (!finished.length && !manual) { console.log("Nobody finished since the last email. No email sent."); process.exit(0); }

// Group by test, then section
const group = rows => {
  const out = {};
  for (const x of rows) ((out[x.test] ||= {})[x.section] ||= []).push(x.name + (x.override ? " (marked by you)" : ""));
  return out;
};
const block = g => Object.entries(g).map(([test, secs]) =>
  `<h3 style="margin:16px 0 6px;font-size:16px">${esc(test)}</h3>` +
  Object.entries(secs).map(([sec, names]) =>
    `<p style="margin:4px 0"><b>${esc(sec)}</b> (${names.length}): ${names.map(esc).join(", ")}</p>`).join("")).join("");

const n = finished.length;
const subject = manual && !n ? "Test: corrections email is working"
  : `Corrections: ${n} student${n === 1 ? "" : "s"} finished${manual ? " (test run)" : " today"}`;
const html = `<div style="font-family:Segoe UI,Arial,sans-serif;font-size:15px;color:#1B2733;max-width:640px">
  <h2 style="margin:0 0 8px;font-size:20px">${esc(subject)}</h2>
  ${n ? `<p style="margin:0 0 4px">These students reached 70% on the reassessment and earned their 15 points back since the last email:</p>${block(group(finished))}`
      : `<p>Nobody has finished since the last email. On a normal day you won't get an email when this happens.</p>`}
  ${retrying.length ? `<h3 style="margin:22px 0 6px;font-size:16px;color:#9A3E00">Still under 70% and retrying (${retrying.length})</h3>${block(group(retrying))}` : ""}
  ${DASHBOARD_URL ? `<p style="margin-top:22px"><a href="${esc(DASHBOARD_URL)}" style="background:#1F6FA8;color:#fff;padding:10px 16px;border-radius:8px;text-decoration:none;font-weight:600">Open the dashboard</a></p>` : ""}
  <p style="color:#5B6B7A;font-size:13px;margin-top:22px">Sent by the Daily corrections email in your homework platform's GitHub repository.</p></div>`;

const s = await fetch("https://api.resend.com/emails", {
  method: "POST", headers: { Authorization: `Bearer ${RESEND_API_KEY}`, "Content-Type": "application/json" },
  body: JSON.stringify({ from: "AP Stats Corrections <onboarding@resend.dev>", to: [TEACHER_EMAIL], subject, html }) });
if (!s.ok) fail(`Resend said: ${await s.text()}. Check RESEND_API_KEY, and that TEACHER_EMAIL is the address you signed up to Resend with.`);
console.log(`Sent "${subject}" to ${TEACHER_EMAIL}.`);
