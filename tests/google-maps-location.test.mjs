import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const maps = require('../assets/aquanic-maps.js');

test('parseCoordsFromLink: google query, @, !3d!4d, osm mlat', () => {
  assert.deepEqual(maps.parseCoordsFromLink('https://www.google.com/maps/search/?api=1&query=18.5204,73.8567'), { lat: 18.5204, lng: 73.8567 });
  assert.deepEqual(maps.parseCoordsFromLink('https://www.google.com/maps/@18.53,73.84,17z'), { lat: 18.53, lng: 73.84 });
  assert.deepEqual(maps.parseCoordsFromLink('https://www.google.com/maps/place/X/data=!3d18.1!4d73.2'), { lat: 18.1, lng: 73.2 });
  assert.deepEqual(maps.parseCoordsFromLink('https://www.openstreetmap.org/?mlat=18.5&mlon=73.8#map=18/18.5/73.8'), { lat: 18.5, lng: 73.8 });
  assert.equal(maps.parseCoordsFromLink('https://maps.app.goo.gl/abc123'), null);
  assert.equal(maps.parseCoordsFromLink(''), null);
  assert.equal(maps.parseCoordsFromLink('https://www.google.com/maps/search/?api=1&query=0,0'), null);
});

test('buildGoogleLink + place id round trip', () => {
  const url = maps.buildGoogleLink(18.5204, 73.8567, 'ChIJ123');
  assert.equal(url, 'https://www.google.com/maps/search/?api=1&query=18.5204,73.8567&query_place_id=ChIJ123');
  assert.deepEqual(maps.parseCoordsFromLink(url), { lat: 18.5204, lng: 73.8567 });
  assert.equal(maps.extractPlaceId(url), 'ChIJ123');
  assert.equal(maps.buildGoogleLink(null, null), '');
});

test('normalizeValue fills coords/link from pasted link, fallback empty', () => {
  const v = maps.normalizeValue({ google_location_link: 'https://www.google.com/maps/@18.53,73.84,17z' });
  assert.equal(v.latitude, 18.53); assert.equal(v.longitude, 73.84);
  const empty = maps.normalizeValue({});
  assert.equal(empty.latitude, null); assert.equal(empty.google_location_link, '');
});

test('no-key fallback: loadGoogle rejects NO_KEY without config', async () => {
  // Node has no fetch to Supabase settings in test env may fail -> empty key.
  await assert.rejects(() => maps.loadGoogle({ key: '', mapId: '' }), /not set|failed/i);
});

test('pages: no Leaflet/Nominatim, picker wired, payloads carry coords', () => {
  const read = f => readFileSync(new URL('../' + f, import.meta.url), 'utf8');
  for (const f of ['Customers.html', 'Delivery.html', 'Map.html']) {
    const s = read(f);
    assert.ok(!/leaflet|nominatim|openstreetmap/i.test(s), f + ' still references Leaflet/OSM');
    assert.ok(s.includes('aquanic-maps.js'), f + ' missing shared maps script');
  }
  assert.ok(read('Customers.html').includes('google_place_id'));
  assert.ok(read('Delivery.html').includes('persistOrderLocation'));
  const pos = read('POS.html');
  assert.ok(pos.includes('p_latitude') && pos.includes('persistOrderLocation') && pos.includes('posMapHost'));
  assert.ok(read('shop/index.html').includes('google_place_id') && read('shop/index.html').includes('mapHost'));
  assert.ok(read('publicorder.html').includes('google_place_id') && read('publicorder.html').includes('mapHost'));
  const settings = read('Settings.html');
  assert.ok(settings.includes('google_maps_browser_key') && settings.includes('testMapsKey'));
  const mig = read('supabase/migrations/202612240009_google_maps_location.sql');
  assert.ok(mig.includes('google_place_id') && mig.includes('set_order_address_location'));
  // No real API key committed anywhere in changed pages
  for (const f of ['Customers.html', 'Delivery.html', 'Map.html', 'POS.html', 'Settings.html', 'shop/index.html', 'publicorder.html', 'assets/aquanic-maps.js']) {
    assert.ok(!/AIza[0-9A-Za-z_-]{20,}/.test(read(f)), f + ' contains an API key');
  }
});
