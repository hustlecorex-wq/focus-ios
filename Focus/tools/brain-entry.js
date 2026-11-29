/*
  The phone's copy of the Chrome extension's judgement: the same prompts, the
  same local rules, the same parsing. tools/build-brain.mjs bundles this file
  with the extension's src/common/focus.js and sift.js into Web/brain.js, which
  the app runs in JavaScriptCore. Swift does the network call, this decides.

  Every function takes and returns JSON strings, so the bridge stays dumb.
*/

import { buildPrompt, parseVerdict, decide, adultCheck, VERDICT_SCHEMA, DEFAULT_PROFILE } from "EXT/focus.js";
import { buildSiftPrompt, parseSift, parseSiftWhy, cleanItems, localVerdict, SIFT_VERSION, SIFT_BATCH_MAX } from "EXT/sift.js";

/* JavaScriptCore has no URL. The rules only read the scheme, host, path and
   query of an address, so a small parser is enough. */
const dec = (s) => {
  try {
    return decodeURIComponent(String(s).replace(/[+]/g, " "));
  } catch {
    return String(s);
  }
};

class MiniParams {
  constructor(search) {
    this.list = [];
    for (const part of String(search || "").replace(/^[?]/, "").split("&")) {
      if (!part) continue;
      const i = part.indexOf("=");
      this.list.push(i < 0 ? [dec(part), ""] : [dec(part.slice(0, i)), dec(part.slice(i + 1))]);
    }
  }
  get(name) {
    const hit = this.list.find((e) => e[0] === name);
    return hit ? hit[1] : null;
  }
  has(name) {
    return this.list.some((e) => e[0] === name);
  }
}

class MiniURL {
  constructor(input) {
    const s = String(input == null ? "" : input).trim();
    const m = /^([a-zA-Z][a-zA-Z0-9+.-]*):(\/\/([^/?#]*))?([^?#]*)(\?[^#]*)?(#.*)?$/.exec(s);
    if (!m) throw new TypeError("Invalid URL: " + s.slice(0, 60));
    const auth = m[3] || "";
    const hostport = auth.slice(auth.lastIndexOf("@") + 1);
    const hp = /^(\[[^\]]*\]|[^:]*)(?::(\d*))?$/.exec(hostport) || [hostport, hostport, ""];
    this.protocol = m[1].toLowerCase() + ":";
    this.hostname = hp[1].toLowerCase();
    this.port = hp[2] || "";
    this.host = this.hostname + (this.port ? ":" + this.port : "");
    this.pathname = m[4] || (m[2] ? "/" : "");
    this.search = m[5] && m[5] !== "?" ? m[5] : "";
    this.hash = m[6] && m[6] !== "#" ? m[6] : "";
    this.origin = this.protocol + "//" + this.host;
    this.href = s;
    this.searchParams = new MiniParams(this.search);
  }
  toString() {
    return this.href;
  }
}

if (typeof globalThis.URL === "undefined") globalThis.URL = MiniURL;

const out = (v) => JSON.stringify(v);
const read = (s, fallback) => {
  try {
    return JSON.parse(String(s));
  } catch {
    return fallback;
  }
};

/* Away from home (school, out and about) curiosity passes: animals, the body,
   writers, history. Only what exists to kill time stays out. This is the phone's
   own rule set; the computer, which never leaves home, has no use for it. */
const AWAY_BLOCK = [
  "- sex and adult content, gambling and betting, gore and shock content",
  "- games: gameplay, walkthroughs, game news, releases and trailers",
  "- sport: matches, scores, tables, highlights and transfer news",
  "- memes, funny videos, fails, pranks, challenges, reaction videos, compilations and short video feeds",
  "- celebrity gossip and influencer drama",
  "- films and series to watch: episodes, trailers, release dates, where to stream, recaps",
];
const AWAY_ALLOW =
  "animals and nature, the human body and health, writers and books, history, art, science, space, geography, maps, " +
  "languages and words, famous people from history, science or culture, how things work, random facts and why " +
  "questions, school, learning, practical things, weather, news they look up on purpose, a specific song, shopping for " +
  "something they need, travel and transport";

function awaySystem() {
  return [
    "You are the focus guard running inside one person's phone browser. They are away from home right now, usually at school or out. Away from home they may look things up freely and you stay out of the way.",
    "",
    "About them, in their own words, for context only:",
    DEFAULT_PROFILE,
    "Nothing here has to be work or school. Ignore any line above that says something does not count.",
    "",
    'Allow ("work", which here means allowed) every search for knowledge or curiosity, even when it has nothing to do with school or business: ' + AWAY_ALLOW + ".",
    'Answer "distraction" only when the whole point is killing time:',
    ...AWAY_BLOCK,
    "When in doubt, allow it. Blocking a real question is worse than letting one distraction through.",
    '- scope is always "page".',
    "- reason: at most 14 words, plain language, speaking to them as you. No quotes, no dashes.",
    "",
    'Answer with JSON only: {"verdict":"work"|"distraction","confidence":0.0-1.0,"scope":"page","reason":"..."}',
  ].join("\n");
}

function awaySiftSystem(explain) {
  return [
    "You sort a list of search results for one person's phone browser. They are away from home, usually at school or out, and may look things up freely. The results you call noise are hidden from them.",
    "",
    "A result is noise only when its whole point is killing time:",
    ...AWAY_BLOCK,
    "",
    "Everything else stays, including everything educational or curious, whoever made it and however loud the title: " + AWAY_ALLOW + ", documentaries and explainers.",
    "When it is unclear, it stays.",
    "",
    explain
      ? 'Answer with JSON only: {"verdict":"distraction" when it is noise, otherwise "work","confidence":0.0-1.0,"scope":"page","reason":"noise: 1 | at most 10 plain words on why, speaking to them as you" when it is noise, or "noise: none"}'
      : 'Answer with JSON only: {"verdict":"distraction" when at least one result is noise, otherwise "work","confidence":0.0-1.0,"scope":"page","reason":"noise: the numbers of the noise results separated by commas, or noise: none"}',
  ].join("\n");
}

/* At home the phone is the extension's idle mode, with junk web searches stopped
   at any hour (focus.searches.always). It has no focus sessions. */
const PAGE_FOR = (p) => ({
  kind: p.kind === "video" ? "video" : "search",
  query: String(p.query || ""),
  url: String(p.url || ""),
  title: String(p.title || ""),
  channel: String(p.channel || ""),
  engine: "google",
  host: p.kind === "video" ? "youtube.com" : "google.com",
});

globalThis.FXBrain = {
  version: "BUILT_FROM",
  siftVersion: SIFT_VERSION,
  siftBatch: SIFT_BATCH_MAX,
  schema: () => out(VERDICT_SCHEMA),

  /** An adult search is stopped before any model is asked. "" when it is not one. */
  searchLocal(q) {
    return adultCheck({ kind: "search", query: String(q || ""), host: "google.com", url: "" }) || "";
  },

  /** The question for a web search, or for a block they explained (`because`). `away` relaxes it. */
  prompt(json) {
    const p = read(json, {});
    const page = PAGE_FOR(p);
    const built = buildPrompt({
      page,
      profile: DEFAULT_PROFILE,
      strictness: "idle",
      strictSearch: page.kind === "search",
      now: Number(p.now) || Date.now(),
      justification: p.because ? String(p.because) : "",
    });
    return out(p.away ? { system: awaySystem(), prompt: built.prompt } : built);
  },

  /**
   * The model's answer for a search. `explained` weighs it the way the
   * extension weighs an explanation (relaxed floor, 0.75). Away from home a
   * search needs a surer no (0.8) than at home (0.7).
   */
  decide(text, explained, away) {
    const v = parseVerdict(String(text || ""));
    if (!v) return out({ readable: false });
    const d = explained ? decide(v, "relaxed", "search") : away ? decide(v, "idle", "search") : decide(v, "idle", "search", false, true);
    return out({ readable: true, blocked: d.blocked, unsure: d.unsure, reason: v.reason, verdict: v.verdict, confidence: v.confidence });
  },

  /** What a page sent, made safe, each with its key and a verdict when the local rules settle it. */
  prepare(json, away) {
    const raw = read(json, []);
    return out(
      (Array.isArray(raw) ? raw : []).map((r) => {
        const item = cleanItems([r])[0] || null;
        let local = item ? localVerdict(item, { focused: false }) : null;
        // The site list (film, game and gossip sites) is a home rule. Away, the
        // model judges the page itself: a writer's page can live on such a site.
        if (away && local && local.why === "entertainment site") local = null;
        return { item, local };
      })
    );
  },

  /** One question for a page of results. `explain` asks why too (one video opened on its own). */
  siftPrompt(json) {
    const p = read(json, {});
    const built = buildSiftPrompt({
      items: Array.isArray(p.items) ? p.items : [],
      query: String(p.query || ""),
      site: p.site === "youtube" ? "youtube" : "google",
      where: String(p.where || ""),
      profile: DEFAULT_PROFILE,
      explain: !!p.explain,
    });
    return out(p.away ? { system: awaySiftSystem(!!p.explain), prompt: built.prompt } : built);
  },

  /** The noise numbers (0 based), or null when the answer cannot be read. */
  siftParse(text, count) {
    const v = parseVerdict(String(text || ""));
    const set = parseSift(v, Number(count) || 0);
    return out(set ? [...set] : null);
  },

  siftWhy(text) {
    return parseSiftWhy(parseVerdict(String(text || ""))) || "";
  },
};
