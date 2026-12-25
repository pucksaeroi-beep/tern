// `make bench`: runs Tern's benchmark steps (Sources/App/Bench.swift) in a throwaway profile with a realistic amount of data.
//   node scripts/bench.mjs [path/to/Tern.app] [--sites]     --sites also loads real pages (needs the network)
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { execFileSync, spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const args = process.argv.slice(2);
const app = args.find((a) => !a.startsWith('--')) || '.build/Tern.app';
const bin = join(app, 'Contents/MacOS/Tern');
const dir = mkdtempSync(join(tmpdir(), 'tern-bench-'));

const TABS = 40, FAVS = 60, ROWS = 20000;
const now = Date.now() / 1000;
const icon = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8Dwn4GBgYEBAAsUAQNkf4zZAAAAAElFTkSuQmCC';

function profile(name, settings = {}) {
  const p = join(dir, name);
  mkdirSync(join(p, 'favicons'), { recursive: true });
  const fav = (i) => ({ id: `f${i}`, title: `Favorite ${i}`, url: `https://site${i}.example/` });
  const list = Array.from({ length: FAVS }, (_, i) => fav(i));
  writeFileSync(join(p, 'favorites.json'), JSON.stringify([...list.slice(0, 14), { id: 'dir1', title: 'Work', children: list.slice(14, 40) }, { id: 'dir2', title: 'Later', children: list.slice(40) }]));
  // Half of the sites have a saved icon, half don't (letter tiles), like a real profile.
  for (let i = 0; i < FAVS; i += 2) writeFileSync(join(p, 'favicons', `site${i}.example.png`), Buffer.from(icon, 'base64'));
  const tabs = Array.from({ length: TABS }, (_, i) => ({ url: i === 0 ? 'tern://guide' : i < 4 ? 'tern://history' : `https://site${i}.example/page/${i}`, title: `Tab number ${i}`, pinned: false, lastViewed: now }));
  writeFileSync(join(p, 'session.json'), JSON.stringify([{ tabs, selected: 0, frame: '{{60, 80}, {1280, 820}}' }]));
  writeFileSync(join(p, 'settings.json'), JSON.stringify({ sidebarCollapsed: false, searchSuggestions: false, restoreSession: true, sleepMinutes: 0, autoCloseHours: 0, downloadsDir: join(p, 'dl'), recordingsDir: join(p, 'rec'), ...settings }));
  const words = ['github', 'wikipedia', 'swift', 'google', 'news', 'docs', 'mail', 'video', 'cloud', 'thai'];
  const sql = ['CREATE TABLE visits (url TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT \'\', visits INTEGER NOT NULL DEFAULT 1, last REAL NOT NULL);', 'CREATE INDEX visits_last ON visits(last);', 'BEGIN;'];
  for (let i = 0; i < ROWS; i++) sql.push(`INSERT INTO visits VALUES('https://${words[i % 10]}.example/${words[(i >> 3) % 10]}/${i}','${words[(i >> 2) % 10]} page ${i} about ${words[(i >> 5) % 10]}',${1 + (i % 9)},${now - i * 97});`);
  sql.push('COMMIT;');
  execFileSync('/usr/bin/sqlite3', [join(p, 'history.sqlite')], { input: sql.join('\n') });
  return p;
}

function run(p, steps, timeout = 180) {
  const f = join(dir, 'steps.json');
  writeFileSync(f, JSON.stringify(steps));
  const r = spawnSync(bin, [], { env: { ...process.env, TERN_USER_DATA: p, TERN_SCRIPT: f, TERN_SCRIPT_TIMEOUT: String(timeout) }, encoding: 'utf8' });
  if (process.env.BENCH_DEBUG) console.log('exit', r.status, r.signal, r.stdout.slice(-1500), r.stderr.slice(-1500));
  return r.stdout.split('\n').filter((l) => /^(bench|script timeout)/.test(l));
}

if (args.includes('--keep')) { console.log(profile('main')); process.exit(0); }   // just make the profile, to run steps by hand
try {
  const p = profile('main');
  run(p, [{ wait: 1500 }]);   // warm the disk cache
  const launches = Array.from({ length: 5 }, () => run(p, [{ bench: 'launch' }])[0]).map((l) => +/(\d+) ms/.exec(l)[1]).sort((a, b) => a - b);
  console.log(`bench launch → window drawn: median ${launches[2]} ms (${launches.join(', ')})`);
  console.log(run(p, [
    { size: [1280, 820] }, { load: true }, { wait: 1200 },
    { bench: 'newtab', n: 9 },
    { select: 1 }, { load: true }, { select: 2 }, { load: true }, { select: 3 }, { load: true }, { select: 0 }, { wait: 800 },
    { bench: 'events', n: 60 }, { bench: 'typing', n: 42 },
  ]).join('\n'));
  if (args.includes('--sites')) {
    const urls = ['https://www.bbc.com/news', 'https://www.theverge.com/', 'https://www.sanook.com/', 'https://www.thairath.co.th/home', 'https://www.cnet.com/', 'https://stackoverflow.com/questions'];
    console.log(run(profile('sites'), [{ size: [1280, 820] }, { load: true }, { wait: 6000 }, { bench: 'sites', urls }], 300).join('\n'));
  }
} finally { rmSync(dir, { recursive: true, force: true }); }
