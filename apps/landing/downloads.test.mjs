import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { runInNewContext } from 'node:vm';
const source = readFileSync(new URL('./public/downloads.js', import.meta.url), 'utf8');
const html = readFileSync(new URL('./public/index.html', import.meta.url), 'utf8');
async function load(navigator, version = '0.2.283', fail = false) {
  const links = Object.fromEntries(['nav-download', 'hero-download', 'closing-download', 'ver', 'windows-zip'].map(id => [id, { href: '#downloads', setAttribute(name, value) { this[name] = value; } }]));
  const choices = ['macos', 'windows', 'linux', 'linux-arm'].map(platformDownload => ({ dataset: { platformDownload } }));
  const fetch = url => {
    if (fail) return Promise.reject();
    // The browser can read GitHub's public JSON. The edge latest.txt redirect
    // does not allow a cross-origin browser read.
    if (url !== 'https://api.github.com/repos/justrach/nanoharness/releases/latest') return Promise.reject();
    return Promise.resolve({ ok: true, json: () => Promise.resolve({ tag_name: 'v' + version }) });
  };
  runInNewContext(source, { navigator, document: { getElementById: id => links[id], querySelectorAll: () => choices }, fetch });
  await new Promise(resolve => setImmediate(resolve));
  return { links, choices };
}
for (const [platform, userAgent, file] of [
  ['MacIntel', 'Macintosh', 'macos-arm64.dmg'], ['Win32', 'Windows NT', 'windows-x86_64.zip'],
  ['Linux x86_64', 'Linux', 'linux-x86_64.tar.gz'], ['Linux aarch64', 'Linux', 'linux-aarch64.tar.gz'],
]) test(`desktop download: ${platform}`, async () => {
  const { links, choices } = await load({ platform, userAgent });
  for (const id of ['nav-download', 'hero-download', 'closing-download']) assert.equal(links[id].href, `https://edge.codegraff.com/releases/harness-0.2.283-${file}`);
  assert.equal(choices.length, 4);
  for (const choice of choices) assert.match(choice.href, /^https:\/\/edge.codegraff.com\/releases\/harness-0.2.283-/);
});
for (const navigator of [{ platform: 'Linux', userAgent: 'Android' }, { platform: 'MacIntel', maxTouchPoints: 5 }, { platform: 'iPhone' }, {}]) test(`mobile/unknown stays at chooser: ${JSON.stringify(navigator)}`, async () => {
  const { links } = await load(navigator);
  assert.equal(links['hero-download'].href, '#downloads');
});
for (const [version, fail] of [['<script>alert(1)</script>', false], ['0.2.65', false], ['0.2.282', false], ['', true]]) test(`safe fallback: ${version}`, async () => {
  const { links } = await load({ platform: 'Win32' }, version, fail);
  assert.equal(links['hero-download'].href, 'https://edge.codegraff.com/releases/harness-0.2.283-windows-x86_64.zip');
});
test('HTML keeps every download button pointed at the downloads section without JavaScript', () => {
  assert.ok(html.includes('id="downloads"'));
  for (const id of ['nav-download', 'hero-download', 'closing-download']) assert.ok(html.includes(`id="${id}" href="#downloads"`));
});
test('the live page loads the download chooser and keeps portable Windows available', () => {
  assert.equal(html.match(/<script defer src="\/downloads\.js"><\/script>/g)?.length, 1);
  for (const platform of ['macos', 'windows', 'linux', 'linux-arm']) assert.ok(html.includes(`data-platform-download="${platform}"`));
  assert.match(html, /id="windows-zip"[^>]+href="https:\/\/github\.com\/justrach\/nanoharness\/releases\/latest\/download\/CodeGraff-windows-x86_64\.zip"/);
  assert.doesNotMatch(html, /github\.com\/justrach\/harness\b/);
});
for (const version of ['0.2.283', '0.2.284', '0.2.1000', '0.3.0', '1.0.0']) test(`Windows ${version} chooses a usable first install`, async () => {
  const { links, choices } = await load({ platform: 'Win32' }, version);
  const installer = version !== '0.2.283';
  const stem = `https://edge.codegraff.com/releases/harness-${version}-windows-x86_64`;
  const url = installer
    ? `https://github.com/justrach/nanoharness/releases/download/v${version}/CodeGraff-windows-x86_64.exe`
    : stem + '.zip';
  for (const id of ['nav-download', 'hero-download', 'closing-download']) {
    assert.equal(links[id].href, url);
    assert.match(links[id]['aria-label'], installer ? /installer/i : /portable zip/i);
  }
  const choice = choices.find(c => c.dataset.platformDownload === 'windows');
  assert.equal(choice.href, url);
  assert.match(choice.textContent, installer ? /installer/i : /portable zip/i);
  assert.equal(links['windows-zip'].hidden, !installer);
  if (installer) assert.equal(links['windows-zip'].href, stem + '.zip');
});
test('a phone can choose either Windows package without starting an automatic download', async () => {
  const { links, choices } = await load({ platform: 'iPhone' }, '0.2.284');
  assert.equal(links['hero-download'].href, '#downloads');
  assert.match(choices.find(c => c.dataset.platformDownload === 'windows').href, /windows-x86_64\.exe$/);
  assert.equal(links['windows-zip'].hidden, false);
});
