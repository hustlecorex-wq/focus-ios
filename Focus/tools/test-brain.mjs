// Web/brain.js the way the phone runs it: no URL, no fetch, no DOM (JavaScriptCore),
// and its answers checked against the extension's own modules imported here directly.
//   node Focus/tools/test-brain.mjs
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const EXT = process.argv[2] || 'C:/Users/mikol/.gemini/My Business Software/the reel blocker extension';
let passed = 0;
let failed = 0;
const check = (name, ok, detail) => {
  if (ok) passed++;
  else failed++;
  console.log((ok ? '  ok    ' : '  FAIL  ') + name + (ok || detail === undefined ? '' : '  -> ' + JSON.stringify(detail)));
};

// The JavaScriptCore stand-in: the language and nothing of the web.
const sandbox = { console };
vm.createContext(sandbox);
vm.runInContext('delete globalThis.URL; delete globalThis.URLSearchParams; delete globalThis.fetch;', sandbox);
check('the sandbox has no URL, like JavaScriptCore', vm.runInContext('typeof URL', sandbox) === 'undefined');
vm.runInContext(fs.readFileSync(path.join(HERE, '..', 'Web', 'brain.js'), 'utf8'), sandbox);
const B = vm.runInContext('FXBrain', sandbox);
check('the bundle loads and says what it was built from', typeof B.prompt === 'function' && /^Focus \d/.test(B.version), B.version);

const focus = await import(pathToFileURL(path.join(EXT, 'src/common/focus.js')).href);
const sift = await import(pathToFileURL(path.join(EXT, 'src/common/sift.js')).href);

console.log('\nSearches');
check('an adult search stops without a model', B.searchLocal('hot sex videos') !== '' && B.searchLocal('how to edit reels') === '');
check('a school question with the word in it passes', B.searchLocal('sex chromosomes biology') === '');
const now = Date.UTC(2026, 10, 29, 9, 0);
const p1 = JSON.parse(B.prompt(JSON.stringify({ kind: 'search', query: 'messi goals', now })));
const want = focus.buildPrompt({
  page: { kind: 'search', query: 'messi goals', url: '', title: '', channel: '', engine: 'google', host: 'google.com' },
  profile: focus.DEFAULT_PROFILE, strictness: 'idle', strictSearch: true, now, justification: '',
});
check('the search prompt is the extension prompt, word for word', p1.system === want.system && p1.prompt === want.prompt);
check('it carries the strict web search rules', p1.system.includes('Web searches (Google'));
const p2 = JSON.parse(B.prompt(JSON.stringify({ kind: 'search', query: 'fifa 26 tips', because: 'I am writing a reel about gaming creators for a client', now })));
check('an explanation goes into the prompt', p2.prompt.includes('they say it is for work because: I am writing a reel'));
const v = (verdict, confidence) => JSON.stringify({ verdict, confidence, scope: 'page', reason: 'Football highlights, not work' });
check('a confident no blocks', JSON.parse(B.decide(v('distraction', 0.9), false)).blocked === true);
check('an unsure no lets it through (floor 0.7)', JSON.parse(B.decide(v('distraction', 0.65), false)).blocked === false);
check('an explanation needs a confident no to stay blocked (0.75)', JSON.parse(B.decide(v('distraction', 0.72), true)).blocked === false && JSON.parse(B.decide(v('distraction', 0.8), true)).blocked === true);
check('a yes passes', JSON.parse(B.decide(v('work', 0.9), false)).blocked === false);
check('nonsense is unreadable, not a verdict', JSON.parse(B.decide('nope', false)).readable === false);

console.log('\nResults');
const raw = [
  { url: 'https://www.youtube.com/watch?v=abcdefghijk&t=3', title: 'How I edit reels', channel: 'Ali Abdaal', duration: '14:03', videoId: 'abcdefghijk' },
  { url: 'https://9gag.com/gag/a1', title: 'Funny cats' },
  { url: 'https://en.wikipedia.org/wiki/Cell_(biology)', title: 'Cell (biology)' },
  { url: 'https://www.youtube.com/shorts/xyzxyzxyz12', title: 'lol' },
  { url: 'javascript:alert(1)', title: 'bad' },
  { url: 'https://blog.example.com/how-to-sell?ref=x', title: 'How to sell', snippet: 'A guide' },
];
const prep = JSON.parse(B.prepare(JSON.stringify(raw)));
const real = raw.map((r) => {
  const item = sift.cleanItems([r])[0] || null;
  return { item, local: item ? sift.localVerdict(item, { focused: false }) : null };
});
check('the small URL parser gives the same keys and local verdicts as a real one', JSON.stringify(prep) === JSON.stringify(real), { prep, real });
check('a video is keyed by its id', prep[0].item.key === 'v:abcdefghijk');
check('a meme site is noise, Wikipedia is kept, a bad link is dropped', prep[1].local.noise === true && prep[2].local.noise === false && prep[4].item === null);
check('a Short is noise before any model', prep[3].local && prep[3].local.noise === true);
const items = prep.filter((x) => x.item && !x.local).map((x) => x.item);
const sp = JSON.parse(B.siftPrompt(JSON.stringify({ items, query: 'how to sell', site: 'google' })));
const spReal = sift.buildSiftPrompt({ items, query: 'how to sell', site: 'google', where: '', profile: focus.DEFAULT_PROFILE, explain: false });
check('the sift prompt is the extension prompt', sp.system === spReal.system && sp.prompt === spReal.prompt);
const ans = JSON.stringify({ verdict: 'distraction', confidence: 0.9, scope: 'page', reason: 'noise: 2' });
check('noise numbers come back 0 based', B.siftParse(ans, 2) === '[1]');
check('"noise: none" is an empty list', B.siftParse(JSON.stringify({ verdict: 'work', confidence: 0.9, scope: 'page', reason: 'noise: none' }), 3) === '[]');
check('one item answered without a number still counts', B.siftParse(JSON.stringify({ verdict: 'distraction', confidence: 0.9, scope: 'page', reason: 'noise: gaming, not work' }), 1) === '[0]');
check('the why is read off an explained answer', B.siftWhy(JSON.stringify({ verdict: 'distraction', confidence: 0.9, scope: 'page', reason: 'noise: 1 | gaming, nothing to learn' })) === 'Gaming, nothing to learn.');
const ex = JSON.parse(B.siftPrompt(JSON.stringify({ items: [prep[0].item], site: 'youtube', explain: true })));
check('one video opened on its own is judged with a reason', ex.prompt.includes('They opened this video on YouTube') && ex.system.includes('noise: 1 |'));
check('lists are asked in the extension batch size', B.siftBatch === sift.SIFT_BATCH_MAX && B.siftVersion === sift.SIFT_VERSION);
check('the schema is the extension schema', B.schema() === JSON.stringify(focus.VERDICT_SCHEMA));
check('no long dashes anywhere in the bundle', !/[\u2013\u2014]/.test(fs.readFileSync(path.join(HERE, '..', 'Web', 'brain.js'), 'utf8')));

console.log('\nAway from home');
const home = JSON.parse(B.prompt(JSON.stringify({ kind: 'search', query: 'how tall is a giraffe', now })));
const out_ = JSON.parse(B.prompt(JSON.stringify({ kind: 'search', query: 'how tall is a giraffe', away: true, now })));
check('away asks a different question about the same search', out_.system !== home.system && out_.prompt === home.prompt);
check('away allows curiosity and blocks games and sport', /animals and nature, the human body/.test(out_.system) && /sport: matches/.test(out_.system) && !out_.system.includes('Web searches (Google'));
check('home is unchanged', home.system.includes('Web searches (Google') && !home.system.includes('away from home'));
check('away needs a surer no', JSON.parse(B.decide(v('distraction', 0.75), false, true)).blocked === false && JSON.parse(B.decide(v('distraction', 0.75), false, false)).blocked === true);
const wiki = [{ url: 'https://www.imdb.com/name/nm0000000/', title: 'A writer', snippet: 'Biography' }];
check('the entertainment site list is a home rule', JSON.parse(B.prepare(JSON.stringify(wiki), false))[0].local.noise === true && JSON.parse(B.prepare(JSON.stringify(wiki), true))[0].local === null);
check('adult and Shorts stay out away too', JSON.parse(B.prepare(JSON.stringify([raw[3]]), true))[0].local.noise === true);
const asp = JSON.parse(B.siftPrompt(JSON.stringify({ items, query: 'sharks', site: 'youtube', away: true })));
check('away sorts lists by its own rules, same answer format', /whole point is killing time/.test(asp.system) && /noise: the numbers/.test(asp.system) && asp.prompt.includes('sharks'));
const aex = JSON.parse(B.siftPrompt(JSON.stringify({ items: [prep[0].item], site: 'youtube', explain: true, away: true })));
check('away explains a single video the same way', aex.system.includes('noise: 1 |'));
check('no long dashes in the away rules', !/[\u2013\u2014]/.test(out_.system + asp.system));

console.log('\n' + passed + ' passed, ' + failed + ' failed');
process.exit(failed ? 1 : 0);
