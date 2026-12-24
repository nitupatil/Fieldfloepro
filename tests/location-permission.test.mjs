import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const maps = require('../assets/aquanic-maps.js');
const read = f => readFileSync(new URL('../' + f, import.meta.url), 'utf8');

test('permission states: prompt asks immediately, granted waits, denied helps', () => {
  assert.equal(maps.permissionAction('prompt'), 'ask');
  assert.equal(maps.permissionAction(null), 'ask'); // no Permissions API -> trigger prompt
  assert.equal(maps.permissionAction('granted'), 'wait');
  assert.equal(maps.permissionAction('denied'), 'help');
  assert.equal(maps.SITE_SETTINGS_URL,
    'chrome://settings/content/siteDetails?site=https%3A%2F%2Faquanic.space');
});

test('denied error keeps code 1 so help box shows; retry re-asks', async () => {
  await assert.rejects(
    () => maps.getCurrentLocation({ getCurrentPosition: (ok, err) => err({ code: 1 }) }),
    e => e.code === 1 && /permission denied/.test(e.message));
  const js = read('assets/aquanic-maps.js');
  assert.ok(js.includes("navigator.permissions.query({ name: 'geolocation' })"));
  assert.ok(js.includes("if (action === 'ask') requestCurrentLocation();"));
  assert.ok(js.includes('currentBtn.onclick = requestCurrentLocation;'));
  assert.ok(js.includes('retryBtn.onclick = requestCurrentLocation;'));
  assert.ok(js.includes('Copy settings link') && js.includes('Retry location'));
  assert.ok(js.includes('cannot open Chrome settings directly'));
  assert.ok(js.includes('Permissions → Location → Allow') || js.includes('Location → Allow'));
  assert.ok(js.includes('Apps → Aquanic → Permissions → Location → Allow'));
  assert.ok(js.includes('navigator.clipboard.writeText(SITE_SETTINGS_URL)'));
  assert.ok(js.includes("if (err.code === 1) { permissionState = 'denied'; showHelp(true); }"));
});

test('POS + Delivery popup auto-ask only for new address, not edit', () => {
  assert.ok(read('POS.html').includes('picker.open({autoLocate:!base})'));
  assert.ok(read('Delivery.html').includes('picker.open({autoLocate:!base})'));
  // search/paste/manual fallback unchanged, saving never blocked
  const js = read('assets/aquanic-maps.js');
  assert.ok(js.includes('Saving is not blocked'));
  assert.ok(js.includes('Or paste Google Maps link'));
});
