import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const manifest = JSON.parse(await readFile(new URL('../public/manifest.json', import.meta.url), 'utf8'));
assert.equal(manifest.name, 'SPLITR');
assert.equal(manifest.short_name, 'SPLITR');
assert.equal(manifest.display, 'standalone');
assert.equal(manifest.theme_color, '#101210');
for (const [file, width, height] of [
  ['../public/icons/splitr-180.png', 180, 180],
  ['../public/icons/splitr-192.png', 192, 192],
  ['../public/icons/splitr-512.png', 512, 512],
]) {
  const png = await readFile(new URL(file, import.meta.url));
  assert.equal(png.subarray(1, 4).toString(), 'PNG');
  assert.equal(png.readUInt32BE(16), width);
  assert.equal(png.readUInt32BE(20), height);
}
const worker = await readFile(new URL('../public/sw.js', import.meta.url), 'utf8');
assert.match(worker, /startsWith\('\/_next\/static\/'\)/);
assert.doesNotMatch(worker, /caches\.open\([^)]*\).*fetch\('\/'/s);
console.log('PWA manifest, app icons, and restricted static asset cache verified.');
