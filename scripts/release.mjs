// Package release/Tern.app as a DMG and publish it as a GitHub release (run via `make release`).
// The app is signed ad-hoc (no Apple developer account), so on first launch macOS asks the user to
// allow it once (see README → Download).
import { cpSync, rmSync, mkdirSync, existsSync, readFileSync, symlinkSync } from 'node:fs';
import { join } from 'node:path';
import { execFileSync } from 'node:child_process';

const name = 'Tern';
const version = readFileSync('VERSION', 'utf8').trim();
const tag = `v${version}`;
const run = (cmd, args) => execFileSync(cmd, args, { stdio: 'inherit' });

if (!existsSync(`release/${name}.app`)) { console.error(`release/${name}.app not found — run \`make dist\` first`); process.exit(1); }
const stage = join('release', 'dmg');
rmSync(stage, { recursive: true, force: true });
mkdirSync(stage);
const app = join(stage, `${name}.app`);
cpSync(`release/${name}.app`, app, { recursive: true, verbatimSymlinks: true });
symlinkSync('/Applications', join(stage, 'Applications'));
run('codesign', ['--force', '--deep', '--sign', '-', app]);

const dmg = join('release', `${name}-mac-arm64.dmg`);
rmSync(dmg, { force: true });
run('hdiutil', ['create', '-volname', name, '-srcfolder', stage, '-ov', '-format', 'UDZO', dmg]);
rmSync(stage, { recursive: true, force: true });

let exists = true;
try { execFileSync('gh', ['release', 'view', tag], { stdio: 'ignore' }); } catch { exists = false; }
if (exists) run('gh', ['release', 'upload', tag, dmg, '--clobber']);
else run('gh', ['release', 'create', tag, dmg, '--title', `${name} ${version}`, '--notes', `${name} ${version} for macOS 11.3+ (Apple Silicon). Open the DMG and drag ${name} into Applications.`]);
console.log(`Released ${dmg} → ${tag}`);
