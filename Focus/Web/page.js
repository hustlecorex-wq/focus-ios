/*
  Focus for iPhone: the part that runs inside Google and YouTube pages.

  The app injects this at document start into its own content world, so the
  page's scripts cannot see it or call the app. It does three things, the same
  three the Chrome extension does on a computer:

    1. Sort lists. Google results and YouTube videos are collected, sent to the
       app in batches ({type: "sift"}), and the ones the app calls noise are
       hidden. Until an answer comes they are dimmed; after 5 seconds without
       one they show anyway (fail open).
    2. Hold a video. On a YouTube watch page the player stays paused and out of
       sight until the app says the video is fine ({type: "gate"}). A blocked
       one never plays a frame: the app takes the page away.
    3. Clean up. No Shorts shelves, no inline previews, no related videos under
       the player, no comments teaser, no ads, no home feed.

  Every answer the app gives is a Promise (WKScriptMessageHandlerWithReply).
*/
(() => {
  "use strict";
  if (window.__fxPage) return;
  window.__fxPage = true;

  const HOST = location.hostname.toLowerCase();
  const YT = /(^|[.])youtube[.]com$/.test(HOST);
  const GOOGLE = /^(www[.])?google[.][a-z.]+$/.test(HOST);
  if (!YT && !GOOGLE) return;

  // WebKit runs this once the <html> element exists; some engines run it before.
  if (!document.documentElement) {
    const mo = new MutationObserver(() => {
      if (!document.documentElement) return;
      mo.disconnect();
      window.__fxPage = false;
      run();
    });
    mo.observe(document, { childList: true });
    return;
  }
  run();

  function run() {
  if (window.__fxPage === "running") return;
  window.__fxPage = "running";
  const ROOT = document.documentElement;
  const SITE = YT ? "youtube" : "google";
  const BATCH = 30;
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.fx;
  const ask = (msg, ms) =>
    handler
      ? Promise.race([Promise.resolve(handler.postMessage(msg)).catch(() => null), sleep(ms || 9000).then(() => null)])
      : Promise.resolve(null);

  /* ---- what is painted ------------------------------------------------ */

  const CSS = `
[data-fx="wait"] { opacity: 0.22; transition: opacity 160ms ease; animation: fx-show 0s linear 5s forwards; }
@keyframes fx-show { to { opacity: 1; } }
[data-fx="noise"]:not(.fx-shown) { display: none !important; }
#fx-note { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin: 10px 12px 12px; padding: 11px 14px;
  border: 1px solid rgba(127,127,127,0.28); border-radius: 12px; font: 400 13px/1.35 -apple-system, system-ui, sans-serif; color: inherit; }
#fx-note button { appearance: none; border: 0; background: none; color: inherit; font: 600 13px/1 -apple-system, system-ui, sans-serif; padding: 6px 2px; opacity: 0.8; }

/* Google: ads */
html[data-fx-site="google"] #tads, html[data-fx-site="google"] #tadsb, html[data-fx-site="google"] #bottomads,
html[data-fx-site="google"] [data-text-ad] { display: none !important; }
/* Google: the Short videos tab (the app turns udm=39 into Web anyway) */
html[data-fx-site="google"] a[href*="udm=39"] { display: none !important; }

/* YouTube: Shorts, previews, the next video, comments, ads, the home feed */
ytm-video-preview, #video-preview-portal > ytm-video-preview,
grid-shelf-view-model:has(ytm-shorts-lockup-view-model), ytm-shorts-lockup-view-model, ytm-reel-shelf-renderer,
ytm-video-with-context-renderer:has(a[href^="/shorts/"]), ytm-rich-item-renderer:has(a[href^="/shorts/"]),
ytm-item-section-renderer[section-identifier="related-items"], ytm-watch-next-secondary-results-renderer,
yt-video-metadata-carousel-view-model, comments-entry-point-teaser-view-model, ytm-comments-entry-point-header-renderer,
.ytp-ce-element, .ytp-endscreen-content, .ytp-autonav-endscreen-countdown-overlay, .ytp-videowall-still, .ytm-autonav-bar,
ytm-promoted-sparkles-web-renderer, ytm-promoted-video-renderer, ytm-companion-ad-renderer, ytm-ad-slot-renderer,
ad-slot-renderer, ytm-companion-slot, ytm-statement-banner-renderer,
html[data-fx-yt-home] ytm-browse ytm-rich-grid-renderer, html[data-fx-yt-home] ytm-feed-nudge-renderer { display: none !important; }

/* A video waiting for its verdict: still and out of sight, a dot where it will play. */
html.fx-hold #player video, html.fx-hold #movie_player video { opacity: 0 !important; }
html.fx-hold #player { position: relative; }
html.fx-hold #player::after { content: ""; position: absolute; left: 50%; top: 50%; width: 10px; height: 10px; margin: -5px 0 0 -5px;
  border-radius: 50%; box-shadow: inset 0 0 0 1.5px rgba(237,237,237,0.85); z-index: 9; }
`;

  function addStyle() {
    if (document.getElementById("fx-style")) return;
    const s = document.createElement("style");
    s.id = "fx-style";
    s.textContent = CSS;
    (document.head || ROOT).appendChild(s);
  }
  addStyle();
  ROOT.setAttribute("data-fx-site", SITE);

  const text = (el) => (el ? (el.textContent || "").replace(/\s+/g, " ").trim() : "");
  const params = () => new URL(location.href).searchParams;

  /* ---- Google --------------------------------------------------------- */

  const HEAD = "h3, [role='heading'][aria-level='3']";

  function unwrap(href) {
    try {
      const u = new URL(href, location.href);
      if (/^(www[.])?google[.]/.test(u.hostname) && u.pathname === "/url") return u.searchParams.get("q") || u.searchParams.get("url") || "";
      return u.href;
    } catch {
      return "";
    }
  }

  const isGoogleUrl = (url) => {
    try {
      return /(^|[.])google[.][a-z.]+$/.test(new URL(url).hostname);
    } catch {
      return true;
    }
  };

  /** The biggest box around one result that holds no other result. */
  function boxOf(a, root) {
    let el = a;
    while (el.parentElement && el.parentElement !== root && el.parentElement !== document.body) {
      if (el.parentElement.querySelectorAll(HEAD).length > 1) break;
      el = el.parentElement;
    }
    return el;
  }

  function googleItems() {
    if (location.pathname !== "/search") return [];
    const root = document.getElementById("rso") || document.getElementById("search") || document.getElementById("main");
    if (!root) return [];
    const out = [];
    for (const h of root.querySelectorAll(HEAD)) {
      const a = h.closest("a[href]") || h.querySelector("a[href]");
      if (!a) continue;
      const url = unwrap(a.getAttribute("href"));
      if (!/^https?:/i.test(url) || isGoogleUrl(url)) continue;
      const el = boxOf(a, root);
      const title = text(h);
      out.push({ el, key: url, item: { url, title, snippet: text(el).replace(title, "").slice(0, 200) } });
    }
    return out;
  }

  /* ---- YouTube -------------------------------------------------------- */

  const YT_ITEMS = [
    "ytm-video-with-context-renderer",
    "ytm-compact-video-renderer",
    "ytm-rich-item-renderer",
    "ytm-playlist-renderer",
    "ytm-compact-playlist-renderer",
    "ytm-radio-renderer",
    "ytm-compact-radio-renderer",
    "ytm-video-card-renderer",
  ].join(",");

  /** Lists worth sorting: search, channels, subscriptions, playlists. The watch page's own list is hidden. */
  function ytListPage() {
    const p = location.pathname;
    return p === "/results" || p === "/playlist" || p.startsWith("/feed/") || /^\/(@|channel\/|c\/|user\/)/.test(p);
  }

  function ytItem(el) {
    const a = el.querySelector('a[href*="/watch?"], a[href*="list="]');
    if (!a) return null;
    let u;
    try {
      u = new URL(a.getAttribute("href"), location.href);
    } catch {
      return null;
    }
    const tag = el.tagName.toLowerCase();
    const isList = /playlist|radio/.test(tag);
    const videoId = !isList && u.pathname === "/watch" ? u.searchParams.get("v") || "" : "";
    const listId = isList ? u.searchParams.get("list") || "" : "";
    if (!videoId && !listId) return null;
    const head = el.querySelector(".media-item-headline, h3, h4, [role='heading']");
    const chan = el.querySelector('a[aria-label^="Go to channel "]');
    let channel = chan ? chan.getAttribute("aria-label").replace(/^Go to channel /, "") : "";
    if (!channel) channel = text(el.querySelector("ytm-badge-and-byline-renderer")).split(/\s[•·]\s/)[0] || "";
    const dur = el.querySelector("ytm-thumbnail-overlay-time-status-renderer");
    return {
      key: videoId ? "v:" + videoId : "l:" + listId,
      item: {
        url: u.href,
        title: text(head) || (a.getAttribute("aria-label") || "").slice(0, 160),
        channel: channel.slice(0, 80),
        duration: text(dur).slice(0, 12),
        videoId,
        listId,
      },
    };
  }

  function ytItems() {
    if (!ytListPage()) return [];
    const out = [];
    for (const el of document.querySelectorAll(YT_ITEMS)) {
      if (el.closest("ytm-item-section-renderer[section-identifier='related-items']")) continue;
      const got = ytItem(el);
      if (got) out.push({ el, key: got.key, item: got.item });
    }
    return out;
  }

  function where() {
    const p = location.pathname;
    if (p.startsWith("/feed/subscriptions")) return "their subscriptions feed";
    if (p === "/playlist") return "a playlist";
    if (/^\/(@|channel\/|c\/|user\/)/.test(p)) return "a channel's videos";
    return "a list of videos";
  }

  function query() {
    const q = params();
    return (YT ? q.get("search_query") : q.get("q")) || "";
  }

  /* ---- sorting -------------------------------------------------------- */

  let queue = [];
  let queueTimer = 0;
  let firstQueued = 0;

  function scan() {
    const found = YT ? ytItems() : googleItems();
    const fresh = [];
    for (const f of found) {
      // YouTube reuses an element for a new video: a new key is judged again.
      if (f.el.getAttribute("data-fx-key") === f.key && f.el.hasAttribute("data-fx")) continue;
      f.el.setAttribute("data-fx-key", f.key);
      f.el.setAttribute("data-fx", "wait");
      f.el.classList.remove("fx-shown");
      fresh.push(f);
    }
    if (fresh.length) enqueue(fresh);
    if (YT) hideShortsTab();
  }

  // Results arrive in waves while a page draws. One question per wave cost several
  // model calls a page; waiting 200 ms (never more than 600) gathers them.
  function enqueue(list) {
    queue.push(...list);
    if (!firstQueued) firstQueued = Date.now();
    clearTimeout(queueTimer);
    const waited = Date.now() - firstQueued;
    queueTimer = setTimeout(flush, waited >= 600 ? 0 : 200);
  }

  async function flush() {
    const batch = queue.splice(0, BATCH);
    firstQueued = queue.length ? Date.now() : 0;
    if (queue.length) queueTimer = setTimeout(flush, 0);
    if (!batch.length) return;
    // Longer than one slow model and its stand-in, so a late answer still hides its junk.
    const reply = await ask({ type: "sift", site: SITE, query: query(), where: where(), items: batch.map((b) => b.item) }, 15000);
    const noise = reply && Array.isArray(reply.noise) ? reply.noise : [];
    batch.forEach((b, i) => {
      if (b.el.getAttribute("data-fx-key") !== b.key) return;
      b.el.setAttribute("data-fx", noise[i] ? "noise" : "ok");
    });
    note();
  }

  /* ---- "N hidden. Show anyway" ---------------------------------------- */

  let revealAt = 0;

  function note() {
    const hidden = document.querySelectorAll('[data-fx="noise"]:not(.fx-shown)').length;
    let n = document.getElementById("fx-note");
    if (!hidden) {
      if (n && !revealAt) n.remove();
      return;
    }
    if (!n) {
      n = document.createElement("div");
      n.id = "fx-note";
      const label = document.createElement("span");
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = "Show anyway";
      button.addEventListener("click", reveal);
      n.append(label, button);
      const anchor = YT
        ? document.querySelector("ytm-search ytm-section-list-renderer, ytm-browse ytm-section-list-renderer, ytm-browse ytm-rich-grid-renderer")
        : document.getElementById("rso");
      if (anchor && anchor.parentElement) anchor.parentElement.insertBefore(n, anchor);
      else (document.body || ROOT).prepend(n);
    }
    n.firstChild.textContent = hidden + (hidden === 1 ? " result hidden as noise." : " results hidden as noise.");
  }

  // Ten seconds of waiting first: long enough to change your mind.
  function reveal() {
    if (revealAt) return;
    revealAt = Date.now() + 10000;
    const button = document.querySelector("#fx-note button");
    const tick = () => {
      const left = Math.ceil((revealAt - Date.now()) / 1000);
      if (left > 0) {
        if (button) button.textContent = "Showing in " + left;
        setTimeout(tick, 250);
        return;
      }
      for (const el of document.querySelectorAll('[data-fx="noise"]')) el.classList.add("fx-shown");
      const n = document.getElementById("fx-note");
      if (n) n.remove();
      revealAt = 0;
    };
    tick();
  }

  function hideShortsTab() {
    for (const el of document.querySelectorAll("ytm-pivot-bar-item-renderer")) {
      if (/^shorts$/i.test(text(el))) el.style.setProperty("display", "none", "important");
    }
  }

  /* ---- the watch page ------------------------------------------------- */

  let holding = false;
  let gateFor = "";

  const onWatch = () => YT && location.pathname === "/watch";

  function pauseAll() {
    for (const v of document.querySelectorAll("video")) {
      try {
        v.pause();
      } catch {}
    }
  }

  function hold() {
    holding = true;
    ROOT.classList.add("fx-hold");
    pauseAll();
  }

  function release() {
    holding = false;
    ROOT.classList.remove("fx-hold");
  }

  // Nothing plays while a verdict is pending, and nothing plays off the watch page
  // (YouTube starts muted previews of the first result in a list).
  document.addEventListener(
    "play",
    (e) => {
      const v = e.target;
      if (!v || v.tagName !== "VIDEO") return;
      if (holding || (YT && !onWatch())) {
        try {
          v.pause();
        } catch {}
      }
    },
    true
  );

  async function gate() {
    if (!onWatch()) {
      gateFor = "";
      release();
      return;
    }
    const url = location.href;
    if (gateFor === url) return;
    gateFor = url;
    hold();
    const started = Date.now();
    // The app answers at once for a video a list already sorted; a new one takes
    // about a second. After 10 seconds it plays whatever happened (fail open).
    while (gateFor === url && Date.now() - started < 10000) {
      const r = await ask({ type: "gate", url }, 4000);
      const state = r && r.state;
      if (gateFor !== url) return;
      if (state === "blocked") return;
      if (state !== "pending") break;
      await sleep(120);
    }
    if (gateFor === url) release();
  }

  /* ---- keeping up with a page that never reloads ---------------------- */

  let lastHref = "";
  let scanTimer = 0;
  let lastScan = 0;

  function changed() {
    if (location.href === lastHref) return;
    lastHref = location.href;
    if (YT) ROOT.toggleAttribute("data-fx-yt-home", location.pathname === "/");
    const n = document.getElementById("fx-note");
    if (n) n.remove();
    revealAt = 0;
    gate();
    scanSoon();
  }

  // A steady beat, never a debounce: a list that keeps redrawing would starve one.
  function scanSoon() {
    if (scanTimer) return;
    const wait = Math.max(0, 250 - (Date.now() - lastScan));
    scanTimer = setTimeout(() => {
      scanTimer = 0;
      lastScan = Date.now();
      addStyle();
      scan();
    }, wait);
  }

  changed();
  setInterval(changed, 250);
  new MutationObserver(scanSoon).observe(ROOT, { childList: true, subtree: true });
  document.addEventListener("DOMContentLoaded", scanSoon);
  addEventListener("pageshow", () => {
    gateFor = "";
    changed();
    gate();
  });
  }
})();
