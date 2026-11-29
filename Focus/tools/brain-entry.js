/*
  The phone's copy of the Chrome extension's judgement: the same prompts, the
  same local rules, the same parsing. tools/build-brain.mjs bundles this file
  with the extension's src/common/focus.js and sift.js into Web/brain.js, which
  the app runs in JavaScriptCore. Swift does the network call, this decides.

  Every function takes and returns JSON strings, so the bridge stays dumb.
*/

import { buildPrompt, parseVerdict, decide, adultCheck, VERDICT_SCHEMA, DEFAULT_PROFILE } from "EXT/focus.js";
import { buildSiftPrompt, parseSift, parseSiftWhy, cleanItems, localVerdict, SIFT_VERSION } from "EXT/sift.js";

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

/* The phone has no focus sessions: it is always the extension's idle mode,
   with junk web searches stopped at any hour (focus.searches.always). */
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
  schema: () => out(VERDICT_SCHEMA),

  /** An adult search is stopped before any model is asked. "" when it is not one. */
  searchLocal(q) {
    return adultCheck({ kind: "search", query: String(q || ""), host: "google.com", url: "" }) || "";
  },

  /** The question for a web search, or for a block they explained (`because`). */
  prompt(json) {
    const p = read(json, {});
    const page = PAGE_FOR(p);
    return out(
      buildPrompt({
        page,
        profile: DEFAULT_PROFILE,
        strictness: "idle",
        strictSearch: page.kind === "search",
        now: Number(p.now) || Date.now(),
        justification: p.because ? String(p.because) : "",
      })
    );
  },

  /**
   * The model's answer for a search. `explained` weighs it the way the
   * extension weighs an explanation (relaxed floor, 0.75).
   */
  decide(text, explained) {
    const v = parseVerdict(String(text || ""));
    if (!v) return out({ readable: false });
    const d = explained ? decide(v, "relaxed", "search") : decide(v, "idle", "search", false, true);
    return out({ readable: true, blocked: d.blocked, unsure: d.unsure, reason: v.reason, verdict: v.verdict, confidence: v.confidence });
  },

  /** What a page sent, made safe, each with its key and a verdict when the local rules settle it. */
  prepare(json) {
    const raw = read(json, []);
    return out(
      (Array.isArray(raw) ? raw : []).map((r) => {
        const item = cleanItems([r])[0] || null;
        return { item, local: item ? localVerdict(item, { focused: false }) : null };
      })
    );
  },

  /** One question for a page of results. `explain` asks why too (one video opened on its own). */
  siftPrompt(json) {
    const p = read(json, {});
    return out(
      buildSiftPrompt({
        items: Array.isArray(p.items) ? p.items : [],
        query: String(p.query || ""),
        site: p.site === "youtube" ? "youtube" : "google",
        where: String(p.where || ""),
        profile: DEFAULT_PROFILE,
        explain: !!p.explain,
      })
    );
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
