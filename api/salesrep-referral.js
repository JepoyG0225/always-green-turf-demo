// Sales-rep referral form (/salesrep-referral) → GHL contact + opportunity.
//
// Creates/updates the contact, tags it for the rep who referred it and for how
// the lead came about (referral vs self-gen), then drops
// an opportunity into the "New Call Center Pipeline" at the "Sales Rep
// Referral" stage. The pipeline and stage are resolved by NAME at request time,
// so renaming/rebuilding them in GHL doesn't need a code change (ids would).
//
// The submitted details (property type, size, service) are written as a contact
// note — best effort, since a failed note must not lose the lead.
//
// GET/POST ?dryRun=1 resolves the pipeline + stage and reports what it found
// without writing anything.

const upsertGhlContact = require("./_ghl-contact");
// The same rules the form runs in the browser. Shared rather than duplicated so
// the blocklist can't drift between the two, and enforced here because a
// client-side check is bypassed by POSTing straight at this endpoint.
const formValidation = require("../js/form-validation.js");

// Spam controls. The form is unlisted and noindexed but the URL is not secret,
// and this endpoint creates a GHL contact, an opportunity and a Slack alert on
// every accepted call — so it defends itself rather than trusting the page.
const MIN_FILL_MS = Number(process.env.REFERRAL_MIN_FILL_MS || 3000);
const RATE_MAX = Number(process.env.REFERRAL_RATE_MAX || 5);
const RATE_WINDOW_MS = Number(process.env.REFERRAL_RATE_WINDOW_MS || 10 * 60 * 1000);

// Per-instance only — serverless means several instances, so this throttles a
// burst rather than enforcing a global quota. That's the right trade here: it
// blunts a flood without a database round-trip on every legitimate referral.
const hits = new Map();
function rateLimited(ip) {
  if (!ip) return false;
  const now = Date.now();
  const recent = (hits.get(ip) || []).filter((t) => now - t < RATE_WINDOW_MS);
  recent.push(now);
  hits.set(ip, recent);
  if (hits.size > 500) for (const [k, v] of hits) if (!v.some((t) => now - t < RATE_WINDOW_MS)) hits.delete(k);
  return recent.length > RATE_MAX;
}

const clientIp = (req) =>
  String(req.headers["x-forwarded-for"] || "").split(",")[0].trim() ||
  String(req.headers["x-real-ip"] || "").trim() || "";

const TOKEN = process.env.GHL_API_TOKEN || "";
const LOC = process.env.GHL_LOCATION_ID || "dpp7zOnwhkHGWhn5lGRd";
const SLACK_TOKEN = process.env.SLACK_BOT_TOKEN || "";
const SLACK_CHANNEL = process.env.SLACK_REFERRAL_CHANNEL || "C096A9CR62Y"; // #workflow-testing
const PIPELINE_NAME = process.env.GHL_REFERRAL_PIPELINE || "New Call Center Pipeline";
const STAGE_NAME = process.env.GHL_REFERRAL_STAGE || "Sales Rep Referral";
const H = { Authorization: `Bearer ${TOKEN}`, Version: "2021-07-28", Accept: "application/json" };

// One tag per lead, picked by rep AND how the lead came about — a self-generated
// lead must never be tagged as a referral. These live here rather than in the
// page because the tag is what the GHL automations key off, so the browser must
// not be able to choose it.
//
// Written lowercase because GHL lowercases tags on write regardless: sending it
// with capitals stores it lowercased anyway (verified against the live API), so
// keeping the map lowercase means the code, Slack and GHL all read the same.
// The referral tags keep their existing spelling so the automations already
// keyed to them keep firing.
const REPS = {
  "Aaron Heimes":    { "Referral": "#salesrepreferralah",     "Self Gen": "#selfgenah" },
  "Aaron Karkhoff":  { "Referral": "#salesrepreferralak",     "Self Gen": "#selfgenak" },
  "Ammon Duffin":    { "Referral": "#salesrepreferralammon",  "Self Gen": "#selfgenammon" },
  "James Haney":     { "Referral": "#salesrepreferraljames",  "Self Gen": "#selfgenjames" },
  "Jason Koening":   { "Referral": "#salesrepreferraljason",  "Self Gen": "#selfgenjason" },
  "Karina Chandler": { "Referral": "#salesrepreferralkarina", "Self Gen": "#selfgenkarina" },
};

const LEAD_TYPES = ["Referral", "Self Gen"];

const SERVICES = [
  "Turf Only",
  "Turf and Pavers",
  "Turf, Gravel, Rock, Pavers, Travertine",
  "Turf / Pergolas / Putting Green",
  "Irrigation / Paver Border",
];

const PROPERTY_TYPES = ["Residential", "HOA Property", "Commercial"];

async function readBody(req) {
  if (req.body && typeof req.body === "object") return req.body;
  if (typeof req.body === "string") { try { return JSON.parse(req.body); } catch { return {}; } }
  const chunks = [];
  for await (const c of req) chunks.push(c);
  try { return JSON.parse(Buffer.concat(chunks).toString() || "{}"); } catch { return {}; }
}

const norm = (s) => String(s || "").trim().toLowerCase().replace(/\s+/g, " ");

// Pipeline ids are stable for the life of a lambda instance — resolve once.
let pipelineCache = null;
async function resolveStage() {
  if (pipelineCache) return pipelineCache;
  const r = await fetch(`https://services.leadconnectorhq.com/opportunities/pipelines?locationId=${LOC}`, { headers: H });
  const d = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(`GHL pipelines ${r.status}: ${d.message || JSON.stringify(d).slice(0, 200)}`);
  const pipelines = d.pipelines || [];
  const pipeline = pipelines.find((p) => norm(p.name) === norm(PIPELINE_NAME));
  if (!pipeline) throw new Error(`GHL pipeline "${PIPELINE_NAME}" not found (have: ${pipelines.map((p) => p.name).join(", ") || "none"})`);
  // Resolved by name so the stage can be rebuilt in GHL without a deploy — but
  // a *rename* still broke it: "Sales Rep Referral" became "Sales Rep Referral/
  // Self Gen" and every referral silently stopped reaching the pipeline. Fall
  // back to a prefix match, and only when exactly one stage matches, so a
  // cosmetic rename can't take the form down while an ambiguous one still errors
  // loudly rather than guessing.
  let stage = (pipeline.stages || []).find((s) => norm(s.name) === norm(STAGE_NAME));
  let stageMatchedBy = "exact";
  if (!stage) {
    const want = norm(STAGE_NAME);
    const near = (pipeline.stages || []).filter((s) => norm(s.name).startsWith(want));
    if (near.length === 1) { stage = near[0]; stageMatchedBy = "prefix"; }
    else if (near.length > 1) {
      throw new Error(`Stage "${STAGE_NAME}" is ambiguous in "${pipeline.name}" — matches: ${near.map((s) => s.name).join(", ")}. Set GHL_REFERRAL_STAGE to the exact name.`);
    }
  }
  if (!stage) throw new Error(`Stage "${STAGE_NAME}" not found in "${pipeline.name}" (have: ${(pipeline.stages || []).map((s) => s.name).join(", ") || "none"})`);
  if (stageMatchedBy !== "exact") console.log("[salesrep-referral] stage matched by prefix — GHL renamed it", { configured: STAGE_NAME, actual: stage.name });
  pipelineCache = { pipelineId: pipeline.id, pipelineName: pipeline.name, stageId: stage.id, stageName: stage.name };
  return pipelineCache;
}

async function createOpportunity({ name, contactId, pipelineId, stageId }) {
  const r = await fetch("https://services.leadconnectorhq.com/opportunities/", {
    method: "POST",
    headers: { ...H, "Content-Type": "application/json" },
    body: JSON.stringify({ locationId: LOC, pipelineId, pipelineStageId: stageId, name, status: "open", contactId }),
  });
  const d = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(`GHL opportunity ${r.status}: ${d.message || JSON.stringify(d).slice(0, 200)}`);
  return (d.opportunity && d.opportunity.id) || d.id || null;
}

// Never let a Slack outage cost us the lead — notification is best effort.
async function notifySlack(text) {
  if (!SLACK_TOKEN) return { sent: false, error: "SLACK_BOT_TOKEN not set" };
  try {
    const r = await fetch("https://slack.com/api/chat.postMessage", {
      method: "POST",
      headers: { Authorization: `Bearer ${SLACK_TOKEN}`, "Content-Type": "application/json; charset=utf-8" },
      body: JSON.stringify({ channel: SLACK_CHANNEL, text }),
    });
    const d = await r.json().catch(() => ({}));
    return { sent: !!d.ok, error: d.ok ? null : d.error || `HTTP ${r.status}` };
  } catch (e) { return { sent: false, error: String(e.message || e) }; }
}

async function addNote(contactId, body) {
  const r = await fetch(`https://services.leadconnectorhq.com/contacts/${contactId}/notes`, {
    method: "POST",
    headers: { ...H, "Content-Type": "application/json" },
    body: JSON.stringify({ body }),
  });
  if (!r.ok) throw new Error(`GHL note ${r.status}: ${(await r.text()).slice(0, 160)}`);
}

// The date and time inputs arrive as "YYYY-MM-DD" and "HH:MM". Formatted by
// splitting the strings rather than via Date: `new Date("2026-08-12")` is UTC
// midnight, so rendering it in Phoenix would show the 11th — a referral booked
// for the wrong day is worse than no date at all. Either part may be missing.
const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
function prettyWhen(dateStr, timeStr) {
  const d = String(dateStr || "").trim();
  const t = String(timeStr || "").trim();
  if (!d && !t) return "";
  const parts = [];
  if (d) {
    const [y, m, day] = d.split("-").map(Number);
    parts.push(y && m >= 1 && m <= 12 && day ? `${MONTHS[m - 1]} ${day}, ${y}` : d);
  }
  if (t) {
    const [hh, mm] = t.split(":").map(Number);
    if (Number.isFinite(hh) && Number.isFinite(mm)) {
      const ampm = hh < 12 ? "AM" : "PM";
      parts.push(`${hh % 12 === 0 ? 12 : hh % 12}:${String(mm).padStart(2, "0")} ${ampm}`);
    } else parts.push(t);
  }
  return parts.join(" at ");
}

// One projection shared by the dry run's success and failure paths. They had
// drifted: the success path was widened for this audit while the failure path
// still returned id/email/tags — and since a bad stage name sends every call
// down the failure path, the widened version was never actually reached.
const contactSummary = (c) => (c ? {
  id: c.id,
  firstName: c.firstName ?? null, lastName: c.lastName ?? null,
  name: c.contactName ?? c.name ?? null,
  email: c.email ?? null, phone: c.phone ?? null,
  source: c.source ?? null, dateAdded: c.dateAdded ?? null,
  tags: c.tags || [],
  _rawKeys: Object.keys(c),
} : null);

module.exports = async function handler(req, res) {
  const dryRun = (req.query && req.query.dryRun === "1");
  if (dryRun) {
    // ?contact=<email|phone> reports the tags GHL actually stored — tags are
    // normalised on write, so what we send isn't necessarily what's there.
    const lookup = (req.query && req.query.contact) || "";
    try {
      const out = { ok: true, dryRun: true, tags: REPS, leadTypes: LEAD_TYPES };
      if (lookup) {
        const c = await upsertGhlContact.findContact({ email: lookup, phone: lookup });
        out.contact = contactSummary(c);
      }
      Object.assign(out, await resolveStage());
      res.status(200).json(out);
    } catch (e) {
      let contact = null;
      if (lookup) { try { contact = contactSummary(await upsertGhlContact.findContact({ email: lookup, phone: lookup })); } catch {} }
      res.status(500).json({ ok: false, dryRun: true, error: String(e.message || e), contact });
    }
    return;
  }
  if (req.method !== "POST") { res.status(405).json({ error: "method not allowed" }); return; }
  if (!TOKEN) { res.status(500).json({ error: "GHL is not configured (GHL_API_TOKEN missing)." }); return; }

  const b = await readBody(req);
  if (b.company) { res.status(200).json({ ok: true }); return; } // honeypot

  const firstName = String(b.firstName || "").trim();
  const lastName = String(b.lastName || "").trim();
  const email = String(b.email || "").trim();
  const phone = String(b.phone || "").trim();
  const street = String(b.street || "").trim();
  const salesRep = String(b.salesRep || "").trim();
  const leadType = String(b.leadType || "").trim();
  const service = String(b.service || "").trim();
  const propertyType = String(b.propertyType || "").trim();
  const areaSize = String(b.areaSize || "").trim();
  const referrer = String(b.referrer || "").trim();
  // Optional — a rep submitting from the driveway shouldn't be blocked on a
  // date the customer hasn't picked yet. Absent means absent, not "today".
  const preferredWhen = prettyWhen(b.preferredDate, b.preferredTime);
  const notes = String(b.notes || "").trim();

  const missing = ["firstName", "lastName", "email", "phone", "street", "salesRep", "leadType", "service", "propertyType", "areaSize"]
    .filter((k) => !String(b[k] || "").trim());
  if (missing.length) { res.status(400).json({ error: `Missing required field(s): ${missing.join(", ")}` }); return; }

  // ── Spam controls ────────────────────────────────────────────────
  // Honeypot: off-screen on the page, so only a bot filling every input reaches
  // here with it set. Answered with 200 rather than an error — telling a bot
  // why it failed just teaches it to try again.
  if (String(b.companyWebsite || "").trim()) {
    console.log("[salesrep-referral] honeypot tripped", { ip: clientIp(req), email });
    res.status(200).json({ ok: true, contactId: null });
    return;
  }

  // Faster than a person could fill this in.
  const renderedAt = Number(b.renderedAt || 0);
  if (renderedAt > 0 && Date.now() - renderedAt < MIN_FILL_MS) {
    console.log("[salesrep-referral] submitted too fast", { ms: Date.now() - renderedAt, ip: clientIp(req), email });
    res.status(429).json({ error: "That submitted unusually fast — please try again." });
    return;
  }

  if (rateLimited(clientIp(req))) {
    console.log("[salesrep-referral] rate limited", { ip: clientIp(req) });
    res.status(429).json({ error: "Too many referrals submitted from here. Please wait a few minutes." });
    return;
  }

  // Disposable domains, non-US phones, gibberish — the checks the page runs,
  // repeated because the page can be skipped entirely.
  const guard = formValidation.scrub({ phone, email });
  if (!guard.ok) { res.status(400).json({ error: guard.reason }); return; }

  // The rep drives the tag, so an unknown one is a hard error rather than an
  // untagged lead nobody is watching.
  const repTags = REPS[salesRep];
  if (!repTags) { res.status(400).json({ error: `Unknown sales rep "${salesRep}".` }); return; }
  if (!LEAD_TYPES.includes(leadType)) { res.status(400).json({ error: `Unknown lead type "${leadType}".` }); return; }
  const tag = repTags[leadType];
  if (!SERVICES.includes(service)) { res.status(400).json({ error: `Unknown service "${service}".` }); return; }
  if (!PROPERTY_TYPES.includes(propertyType)) { res.status(400).json({ error: `Unknown property type "${propertyType}".` }); return; }

  try {
    // Contact first, always. The opportunity needs an extra GHL scope, and a
    // referral that lands as a tagged contact is recoverable — one that 500s
    // back at the rep is lost.
    const contact = await upsertGhlContact({
      firstName, lastName, email, phone,
      address1: street,
      city: String(b.city || "").trim(),
      state: String(b.state || "").trim(),
      postalCode: String(b.postalCode || "").trim(),
      tags: [tag],
      source: `Sales Rep Referral — ${salesRep}`,
    });
    if (!contact.id) throw new Error("GHL upsert returned no contact id");

    let opportunityId = null, opportunityError = null, stage = null;
    try {
      stage = await resolveStage();
      opportunityId = await createOpportunity({
        name: `${firstName} ${lastName} — ${leadType} (${salesRep})`,
        contactId: contact.id,
        pipelineId: stage.pipelineId,
        stageId: stage.stageId,
      });
    } catch (e) { opportunityError = String(e.message || e); console.error("[salesrep-referral] opportunity failed:", opportunityError); }

    // Details GHL has no first-class field for. Never fatal.
    let noteError = null;
    try {
      await addNote(contact.id, [
        `Sales Rep Referral — submitted via /salesrep-referral`,
        `Referred by: ${salesRep}`,
        `Lead type: ${leadType}`,
        `Service: ${service}`,
        `Property type: ${propertyType}`,
        `Approx. area: ${areaSize}`,
        `Address: ${[street, b.city, b.state, b.postalCode].filter(Boolean).join(", ")}`,
        preferredWhen ? `Preferred: ${preferredWhen}` : "",
        notes ? `Notes: ${notes}` : "",
        referrer ? `Referrer param: ${referrer}` : "",
      ].filter(Boolean).join("\n"));
    } catch (e) { noteError = String(e.message || e); console.error("[salesrep-referral] note failed:", noteError); }

    const slack = await notifySlack([
      `🌱 *New Sales Rep Referral*`,
      `*Customer:* ${firstName} ${lastName} <${email}> · ${phone}`,
      `*Referred by:* ${salesRep}`,
      `*Lead type:* ${leadType}  \`${tag}\``,
      `*Service:* ${service}`,
      `*Property:* ${propertyType} · ${areaSize}`,
      `*Address:* ${[street, b.city, b.state, b.postalCode].filter(Boolean).join(", ")}`,
      ...(preferredWhen ? [`*Preferred:* ${preferredWhen}`] : []),
      ...(notes ? [`*Notes:* ${notes}`] : []),
      `*GHL contact:* <https://app.gohighlevel.com/v2/location/${LOC}/contacts/detail/${contact.id}|${contact.new ? "created" : "updated"}>`,
      opportunityId
        ? `*Pipeline:* ${stage.pipelineName} → ${stage.stageName}`
        : `⚠️ *Pipeline:* not added — ${opportunityError}`,
    ].join("\n"));

    console.log("[salesrep-referral] " + JSON.stringify({ ts: new Date().toISOString(), contactId: contact.id, opportunityId, salesRep, leadType, tag, service, opportunityError, noteError, slack }));
    res.status(200).json({
      ok: true, contactId: contact.id, contactNew: contact.new, tag,
      opportunityId, pipeline: stage && stage.pipelineName, stage: stage && stage.stageName,
      opportunityError, noteError, slack,
    });
  } catch (e) {
    const msg = String(e.message || e);
    console.error("[salesrep-referral] failed:", msg);
    res.status(502).json({ error: msg });
  }
};

module.exports.REPS = REPS;
module.exports.SERVICES = SERVICES;
module.exports.LEAD_TYPES = LEAD_TYPES;
