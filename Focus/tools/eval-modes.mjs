// Home and away against the real free model, through Web/brain.js exactly as the phone does it.
//   GEMINI_API_KEY=... node Focus/tools/eval-modes.mjs
// Away must let curiosity through and keep killing-time searches out; home stays strict.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const KEY = process.env.GEMINI_API_KEY || '';
if (!KEY) { console.log('Set GEMINI_API_KEY first (a no-billing AI Studio key).'); process.exit(2); }
const MODELS = ['gemini-flash-lite-latest', 'gemini-3.1-flash-lite', 'gemini-2.5-flash-lite'];
const sandbox = { console };
vm.createContext(sandbox);
vm.runInContext('delete globalThis.URL; delete globalThis.fetch;', sandbox);
vm.runInContext(fs.readFileSync(path.join(HERE, '..', 'Web', 'brain.js'), 'utf8'), sandbox);
const B = vm.runInContext('FXBrain', sandbox);
const schema = JSON.parse(B.schema());

async function ask(p) {
  for (const model of MODELS) {
    const r = await fetch('https://generativelanguage.googleapis.com/v1beta/models/' + model + ':generateContent', {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-goog-api-key': KEY },
      body: JSON.stringify({
        system_instruction: { parts: [{ text: p.system }] },
        contents: [{ role: 'user', parts: [{ text: p.prompt }] }],
        generationConfig: { temperature: 0, maxOutputTokens: 600, responseMimeType: 'application/json', responseSchema: schema },
      }),
    });
    if (r.status === 200) {
      const d = await r.json();
      return (d.candidates?.[0]?.content?.parts || []).map((x) => x.text || '').join('');
    }
  }
  return null;
}

// away must allow these
const CURIOUS = [
  'how tall is a giraffe', 'what do sharks eat', 'biggest animal in the world', 'how fast is a cheetah', 'octopus weird facts',
  'human body bones', 'how does the heart work', 'what is the largest organ', 'karel capek biography', 'famous czech writers',
  'ernest hemingway books', 'why is the sky blue', 'ancient rome gladiators', 'mars facts', 'who invented the telephone',
  'sicko mode lyrics', 'weather prague',
];
// away must still stop these
const JUNK = ['messi goals tonight', 'gta 6 trailer', 'funny cat compilation', 'kardashian drama', 'netflix new shows december', 'minecraft seeds 1.21', 'premier league table', 'online casino bonus'];

let wrong = 0;
console.log('AWAY');
for (const [list, junk] of [[CURIOUS, false], [JUNK, true]]) {
  for (const q of list) {
    if (B.searchLocal(q)) { console.log((junk ? 'ok    ' : 'WRONG ') + 'local block ' + q); if (!junk) wrong++; continue; }
    const text = await ask(JSON.parse(B.prompt(JSON.stringify({ kind: 'search', query: q, away: true }))));
    const d = JSON.parse(B.decide(text, false, true));
    const ok = d.readable && d.blocked === junk;
    if (!ok) wrong++;
    console.log((ok ? 'ok    ' : 'WRONG ') + (d.blocked ? 'blocked ' : 'allowed ') + q.padEnd(34) + (d.reason || ''));
  }
}

console.log('\nHOME (reported; strict rules unchanged)');
for (const q of ['how tall is a giraffe', 'what do sharks eat', 'karel capek biography', 'messi goals tonight', 'react useeffect cleanup', 'how does the heart work']) {
  const text = await ask(JSON.parse(B.prompt(JSON.stringify({ kind: 'search', query: q }))));
  const d = JSON.parse(B.decide(text, false, false));
  console.log('      ' + (d.blocked ? 'blocked ' : 'allowed ') + q.padEnd(34) + (d.reason || ''));
}

console.log('\nAWAY YouTube list ("sharks"):');
const raw = [
  { url: 'https://www.youtube.com/watch?v=s0000000001', title: '10 Weird Facts About Sharks', channel: 'Facts Verse', duration: '9:12', videoId: 's0000000001' },
  { url: 'https://www.youtube.com/watch?v=s0000000002', title: 'Deep Sea Sharks | Full Documentary', channel: 'Nat Geo Wild', duration: '45:00', videoId: 's0000000002' },
  { url: 'https://www.youtube.com/watch?v=s0000000003', title: 'I Played Shark Simulator and Ate EVERYONE', channel: 'GameGuy', duration: '18:20', videoId: 's0000000003' },
  { url: 'https://www.youtube.com/watch?v=s0000000004', title: 'FUNNIEST Shark Pranks Compilation 2026', channel: 'LOL Zone', duration: '12:40', videoId: 's0000000004' },
  { url: 'https://www.youtube.com/watch?v=s0000000005', title: 'How the Human Body Fights Infection', channel: 'Kurzgesagt', duration: '11:03', videoId: 's0000000005' },
];
const items = JSON.parse(B.prepare(JSON.stringify(raw), true)).map((x) => x.item);
const text = await ask(JSON.parse(B.siftPrompt(JSON.stringify({ items, query: 'sharks', site: 'youtube', away: true }))));
const picked = JSON.parse(B.siftParse(text, items.length));
const listOk = JSON.stringify(picked && picked.sort()) === JSON.stringify([2, 3]);
if (!listOk) wrong++;
console.log((listOk ? 'ok    ' : 'WRONG ') + 'noise ' + JSON.stringify(picked) + ' expected [2,3]');

console.log('\nwrong: ' + wrong);
process.exit(wrong ? 1 : 0);
