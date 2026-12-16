import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { accessSync, constants } from 'node:fs';
import { join } from 'node:path';
import { createInterface } from 'node:readline';

const [, , app] = process.argv;
assert(app, 'Usage: node scripts/check-mac-package.mjs path/to/open-flow.app');

const contents = join(app, 'Contents');
const plist = join(contents, 'Info.plist');
const resourceDir = join(contents, 'Resources');
const sidecar = join(resourceDir, 'bin', 'open-flow-sidecar');
const readPlist = (key) => execFileSync('plutil', ['-extract', key, 'raw', plist], { encoding: 'utf8' }).trim();
assert.equal(readPlist('CFBundleIdentifier'), 'com.openflow.dictation');
assert.equal(readPlist('LSMinimumSystemVersion'), '13.0');
assert.match(readPlist('NSMicrophoneUsageDescription'), /dictation/);
assert.equal(execFileSync('lipo', ['-archs', sidecar], { encoding: 'utf8' }).trim(), 'arm64');
accessSync(join(resourceDir, readPlist('CFBundleIconFile')));
accessSync(join(resourceDir, 'tray', 'tray-template.png'));
accessSync(join(resourceDir, 'tray', 'tray-template@2x.png'));
accessSync(join(resourceDir, 'bin', 'swift-transformers_Hub.bundle', 'Contents', 'Info.plist'));
accessSync(join(resourceDir, 'bin', 'swift-crypto_Crypto.bundle', 'Contents', 'Info.plist'));
accessSync(join(resourceDir, 'app.asar'));
accessSync(sidecar, constants.X_OK);
const sqliteBinding = join(resourceDir, 'app.asar.unpacked', 'node_modules', 'better-sqlite3', 'build', 'Release', 'better_sqlite3.node');
const electron = join(contents, 'MacOS', readPlist('CFBundleExecutable'));
execFileSync(electron, ['-e', 'if (typeof require(process.argv[1]).Database !== "function") process.exit(1)', sqliteBinding], {
  env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' },
});

const child = spawn(sidecar, [], { stdio: ['pipe', 'pipe', 'inherit'] });
const timeout = setTimeout(() => child.kill('SIGKILL'), 10_000);
let ready = false;
let receivedPermissions = false;
const lines = createInterface({ input: child.stdout });
lines.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.type === 'ready' && !ready) {
    ready = true;
    const modelName = 'openai_whisper-base.en';
    child.stdin.write(JSON.stringify({
      type: 'init',
      settings: {
        hotkey: { keycode: 61, modifiers: 0, mode: 'pushToTalk' },
        model: modelName,
        maxRecordingSeconds: 60,
        historyEnabled: false,
        showRecordingHud: false,
      },
      dictionary: [],
      modelName,
      downloadBase: '/private/tmp',
      paused: true,
    }) + '\n');
  } else if (message.type === 'permissions' && !receivedPermissions) {
    receivedPermissions = true;
    child.stdin.end('{"type":"shutdown"}\n');
  }
});
try {
  const [code, signal] = await once(child, 'close');
  assert(ready, 'The packaged helper never reported ready');
  assert(receivedPermissions, 'The packaged helper did not handle initialization');
  assert.equal(signal, null);
  assert.equal(code, 0);
  console.log('Verified app metadata, bundled resources, SQLite, and Swift helper startup.');
} finally {
  clearTimeout(timeout);
}
