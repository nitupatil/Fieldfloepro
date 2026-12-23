import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const maps = require('../assets/aquanic-maps.js');
const read = f => readFileSync(new URL('../' + f, import.meta.url), 'utf8');

test('parseCoordsFromLink: Google full links + OSM', () => {
  assert.deepEqual(maps.parseCoordsFromLink('https://www.google.com/maps/search/?api=1&query=18.5204,73.8567'), { lat: 18.5204, lng: 73.8567 });
  assert.deepEqual(maps.parseCoordsFromLink('https://www.google.com/maps/@18.53,73.84,17z'), { lat: 18.53, lng: 73.84 });
  assert.deepEqual(maps.parseCoordsFromLink('https://www.google.com/maps/place/X/@18.9,73.9,17z/data=!3d18.1!4d73.2'), { lat: 18.1, lng: 73.2 });
  assert.deepEqual(maps.parseCoordsFromLink('https://www.google.com/maps/dir/?api=1&destination=18.52,73.85'), { lat: 18.52, lng: 73.85 });
  assert.deepEqual(maps.parseCoordsFromLink('https://maps.google.com/?q=18.52,73.85'), { lat: 18.52, lng: 73.85 });
  assert.deepEqual(maps.parseCoordsFromLink('https://www.google.com/maps?ll=18.52,73.85&z=17'), { lat: 18.52, lng: 73.85 });
  assert.deepEqual(maps.parseCoordsFromLink('https://www.openstreetmap.org/?mlat=18.5&mlon=73.8#map=18/18.5/73.8'), { lat: 18.5, lng: 73.8 });
  assert.equal(maps.parseCoordsFromLink('https://maps.app.goo.gl/abc123'), null);
  assert.equal(maps.isShortGoogleLink('https://maps.app.goo.gl/abc123'), true);
  assert.equal(maps.isShortGoogleLink('https://www.google.com/maps/@18.5,73.8,17z'), false);
  assert.equal(maps.parseCoordsFromLink(''), null);
  assert.equal(maps.parseCoordsFromLink('https://www.google.com/maps/search/?api=1&query=0,0'), null);
});

test('directionsUrl: exact lat,lng destination, fallbacks', () => {
  assert.equal(
    maps.directionsUrl({ latitude: 18.5204, longitude: 73.8567 }),
    'https://www.google.com/maps/dir/?api=1&destination=18.5204%2C73.8567&travelmode=driving');
  assert.equal(
    maps.directionsUrl({ google_location_link: 'https://www.google.com/maps/@18.53,73.84,17z' }),
    'https://www.google.com/maps/dir/?api=1&destination=18.53%2C73.84&travelmode=driving');
  assert.ok(maps.directionsUrl({ google_location_link: 'https://maps.app.goo.gl/abc' })
    .includes('destination=' + encodeURIComponent('https://maps.app.goo.gl/abc')));
  assert.ok(maps.directionsUrl({ full_address: 'Bavdhan, Pune' })
    .includes('destination=' + encodeURIComponent('Bavdhan, Pune')));
  assert.equal(maps.directionsUrl({}), '#');
  assert.ok(maps.directionsUrl({ latitude: 18.5, longitude: 73.8 }, { lat: 18.52, lng: 73.85 })
    .includes('&origin=18.52,73.85&destination=18.5%2C73.8'));
});

test('buildGoogleLink + normalize from pasted link', () => {
  const url = maps.buildGoogleLink(18.5204, 73.8567, 'ChIJ123');
  assert.deepEqual(maps.parseCoordsFromLink(url), { lat: 18.5204, lng: 73.8567 });
  assert.equal(maps.extractPlaceId(url), 'ChIJ123');
  const v = maps.normalizeValue({ google_location_link: 'https://www.google.com/maps/@18.53,73.84,17z' });
  assert.equal(v.latitude, 18.53); assert.equal(v.longitude, 73.84);
  assert.equal(v.location_source, 'google_link');
  assert.equal(maps.normalizeValue({}).latitude, null);
});

test('Photon/Nominatim normalize', () => {
  const p = maps.normalizePhoton({ features: [{ properties: { name: 'Bavdhan', city: 'Pune', state: 'Maharashtra', country: 'India' }, geometry: { coordinates: [73.78, 18.51] } }] });
  assert.equal(p[0].latitude, 18.51); assert.equal(p[0].longitude, 73.78);
  assert.ok(p[0].label.includes('Bavdhan'));
  const n = maps.normalizeNominatim([{ display_name: 'Bavdhan, Pune', lat: '18.51', lon: '73.78' }]);
  assert.deepEqual([n[0].latitude, n[0].longitude, n[0].source], [18.51, 73.78, 'nominatim']);
});

test('free stack: Leaflet/OSM/Photon, no Google API key anywhere', () => {
  const js = read('assets/aquanic-maps.js');
  assert.ok(js.includes('leaflet@1.9.4') && js.includes('tile.openstreetmap.org'));
  assert.ok(js.includes('photon.komoot.io') && js.includes('nominatim.openstreetmap.org'));
  assert.ok(js.includes('OpenStreetMap') && js.includes('550'));
  for (const f of ['Customers.html', 'Delivery.html', 'Map.html', 'POS.html', 'Orders.html', 'Settings.html', 'shop/index.html', 'publicorder.html', 'assets/aquanic-maps.js', 'supabase/migrations/202612240009_google_maps_location.sql']) {
    const s = read(f);
    assert.ok(!/maps\.googleapis\.com|google_maps_browser_key|PlaceAutocomplete|AIza[0-9A-Za-z_-]{20,}/.test(s), f + ' still needs Google API key');
  }
  for (const f of ['Customers.html', 'Delivery.html', 'Map.html', 'POS.html', 'Orders.html', 'shop/index.html', 'publicorder.html']) {
    assert.ok(read(f).includes('aquanic-maps.js'), f + ' missing shared picker');
  }
  assert.ok(read('Delivery.html').includes('directionsUrl') && read('Delivery.html').includes('Directions'));
  assert.ok(read('Orders.html').includes('directionsUrl') && read('Orders.html').includes('Directions'));
  assert.ok(read('Map.html').includes('directionsUrl'));
  assert.ok(read('Settings.html').includes('testFreeSearch') && read('Settings.html').includes('no API key'));
  const mig = read('supabase/migrations/202612240009_google_maps_location.sql');
  assert.ok(mig.includes('location_source') && mig.includes('set_order_address_location') && !mig.includes('google_maps_browser_key'));
  assert.ok(existsSync(new URL('../supabase/functions/resolve-map-link/index.ts', import.meta.url)));
  const fn = read('supabase/functions/resolve-map-link/index.ts');
  assert.ok(fn.includes('maps.app.goo.gl') && fn.includes('ALLOWED_HOSTS') && fn.includes('redirect: "manual"'));
});

test('current location: prominent top button, handler, source, errors', async () => {
  const js = read('assets/aquanic-maps.js');
  assert.ok(js.includes('📍 Use my current location'));
  assert.ok(js.includes('aq-map-current') && js.includes('min-height:54px'));
  assert.ok(js.indexOf('box.append(currentBtn') < js.indexOf('searchRow, results'));
  assert.ok(js.includes('📍 Getting your location…') && js.includes('aria-busy'));
  let opts;
  const geo = { getCurrentPosition: (ok, err, o) => { opts = o; ok({ coords: { latitude: 18.52087, longitude: 73.7729, accuracy: 12.4 } }); } };
  const loc = await maps.getCurrentLocation(geo);
  assert.deepEqual(opts, { enableHighAccuracy: true, timeout: 15000, maximumAge: 0 });
  assert.equal(loc.latitude, 18.52087); assert.equal(loc.longitude, 73.7729);
  assert.equal(loc.location_source, 'current_location');
  assert.equal(loc.google_location_link, 'https://www.google.com/maps/search/?api=1&query=18.52087,73.7729');
  assert.equal(loc.accuracy, 12.4);
  await assert.rejects(() => maps.getCurrentLocation({ getCurrentPosition: (ok, err) => err({ code: 1 }) }), /permission denied/);
  await assert.rejects(() => maps.getCurrentLocation({ getCurrentPosition: (ok, err) => err({ code: 3 }) }), /timed out/);
  await assert.rejects(() => maps.getCurrentLocation(null), /not supported/);
});
