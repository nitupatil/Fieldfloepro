/* Aquanic FREE location picker — no Google API key / billing.
   Map: Leaflet + OpenStreetMap tiles. Search: Photon (Komoot) biased to Pune,
   Nominatim fallback. Reverse: Nominatim. Paste a Google Maps link to store
   exact latitude/longitude; Directions opens Google Maps at those coords.
   Free-service respect: 550ms search debounce, result/reverse cache,
   Nominatim calls throttled, OSM/Photon attribution shown. */
(function (root) {
  'use strict';
  var SUPABASE_URL = 'https://pldwrbjolcytodqedrqc.supabase.co';
  var SUPABASE_KEY = 'sb_publishable_NvlCKo8LQFIi74V0FPgZ_Q_qT40YS77';
  var PUNE = { lat: 18.5204, lng: 73.8567 };
  var leafletPromise = null;
  var searchCache = {}, reverseCache = {}, lastNominatimAt = 0;

  function validCoords(lat, lng) {
    lat = Number(lat); lng = Number(lng);
    return Number.isFinite(lat) && Number.isFinite(lng) && Math.abs(lat) <= 90 && Math.abs(lng) <= 180 && !(lat === 0 && lng === 0);
  }
  function parseCoordsFromLink(raw) {
    if (!raw) return null;
    var s = String(raw);
    try { s = decodeURIComponent(s); } catch (e) {}
    var num = '(-?\\d{1,3}(?:\\.\\d+)?)';
    var patterns = [
      new RegExp('!3d' + num + '!4d' + num),
      new RegExp('[?&](?:q|query|destination|ll|center)=' + num + '[,;~ ]+' + num, 'i'),
      new RegExp('[?&]mlat=' + num + '&mlon=' + num, 'i'),
      new RegExp('[?&]mlon=' + num + '&mlat=' + num, 'i'),
      new RegExp('@' + num + ',\\s*' + num)
    ];
    for (var i = 0; i < patterns.length; i++) {
      var m = s.match(patterns[i]);
      if (m) {
        var lat = Number(i === 3 ? m[2] : m[1]), lng = Number(i === 3 ? m[1] : m[2]);
        if (validCoords(lat, lng)) return { lat: lat, lng: lng };
      }
    }
    return null;
  }
  function isShortGoogleLink(raw) {
    try {
      var u = new URL(String(raw || '').trim());
      return /(^|\.)maps\.app\.goo\.gl$/i.test(u.hostname) || /(^|\.)goo\.gl$/i.test(u.hostname);
    } catch (e) { return false; }
  }
  function extractPlaceId(raw) {
    if (!raw) return null;
    var s = String(raw);
    try { s = decodeURIComponent(s); } catch (e) {}
    var m = s.match(/[?&](?:query_place_id|place_id)=([^&#]+)/i) || s.match(/!1s(ChI[^!]+)/);
    return m ? m[1] : null;
  }
  function buildGoogleLink(lat, lng, placeId) {
    if (!validCoords(lat, lng)) return '';
    var url = 'https://www.google.com/maps/search/?api=1&query=' + Number(lat) + ',' + Number(lng);
    if (placeId) url += '&query_place_id=' + encodeURIComponent(placeId);
    return url;
  }
  /* Exact Directions: destination=LAT,LNG when coords known (stored or parsed
     from the saved Google link); else the saved link/address as destination. */
  function directionsUrl(input, origin) {
    input = input || {};
    var a = input.address || input.addresses || input;
    var lat = a.latitude != null ? a.latitude : (a.lat != null ? a.lat : input.latitude);
    var lng = a.longitude != null ? a.longitude : (a.lng != null ? a.lng : input.longitude);
    var link = a.google_location_link || input.google_location_link || '';
    if (!validCoords(lat, lng) && link) { var p = parseCoordsFromLink(link); if (p) { lat = p.lat; lng = p.lng; } }
    var dest = null;
    if (validCoords(lat, lng)) dest = Number(lat) + ',' + Number(lng);
    else if (link) dest = link;
    else if (a.full_address || input.full_address || a.address) dest = a.full_address || input.full_address || a.address;
    if (!dest) return '#';
    var url = 'https://www.google.com/maps/dir/?api=1';
    if (origin && validCoords(origin.lat, origin.lng)) url += '&origin=' + Number(origin.lat) + ',' + Number(origin.lng);
    url += '&destination=' + encodeURIComponent(dest) + '&travelmode=driving';
    return url;
  }
  function normalizeValue(v) {
    v = v || {};
    var lat = v.latitude != null ? v.latitude : v.lat, lng = v.longitude != null ? v.longitude : v.lng;
    var placeId = v.google_place_id || v.place_id || v.placeId || null;
    var link = v.google_location_link || v.link || '';
    if (!validCoords(lat, lng) && link) { var p = parseCoordsFromLink(link); if (p) { lat = p.lat; lng = p.lng; } }
    if (!placeId && link) placeId = extractPlaceId(link);
    var has = validCoords(lat, lng);
    return {
      latitude: has ? Number(lat) : null, longitude: has ? Number(lng) : null,
      google_place_id: placeId || null,
      location_source: v.location_source || (link && has ? 'google_link' : (has ? 'pin' : null)),
      google_location_link: link || (has ? buildGoogleLink(lat, lng, placeId) : ''),
      formatted_address: v.formatted_address || v.address || '',
      address_components: v.address_components || null
    };
  }

  /* ---- free search: Photon primary, Nominatim fallback ---- */
  function normalizePhoton(json) {
    return ((json && json.features) || []).map(function (f) {
      var p = f.properties || {}, c = (f.geometry && f.geometry.coordinates) || [];
      var parts = [p.name, p.housenumber, p.street, p.district, p.city, p.county, p.state, p.postcode, p.country]
        .filter(function (x, i, arr) { return x && arr.indexOf(x) === i; });
      return { label: parts.join(', '), latitude: Number(c[1]), longitude: Number(c[0]), source: 'photon' };
    }).filter(function (r) { return r.label && validCoords(r.latitude, r.longitude); });
  }
  function normalizeNominatim(json) {
    return (Array.isArray(json) ? json : []).map(function (r) {
      return { label: r.display_name || '', latitude: Number(r.lat), longitude: Number(r.lon), source: 'nominatim' };
    }).filter(function (r) { return r.label && validCoords(r.latitude, r.longitude); });
  }
  function fetchJson(url) {
    return fetch(url, { headers: { Accept: 'application/json' } }).then(function (r) {
      if (!r.ok) throw new Error('HTTP ' + r.status);
      return r.json();
    });
  }
  function nominatimGate() {
    var wait = Math.max(0, 1100 - (Date.now() - lastNominatimAt));
    lastNominatimAt = Date.now() + wait;
    return new Promise(function (res) { setTimeout(res, wait); });
  }
  function searchPlaces(query) {
    var q = String(query || '').trim();
    if (q.length < 3) return Promise.resolve([]);
    var key = q.toLowerCase();
    if (searchCache[key]) return Promise.resolve(searchCache[key]);
    var photon = 'https://photon.komoot.io/api/?q=' + encodeURIComponent(q) +
      '&limit=6&lang=en&lat=' + PUNE.lat + '&lon=' + PUNE.lng;
    return fetchJson(photon).then(normalizePhoton).catch(function () { return []; })
      .then(function (results) {
        if (results.length) return results;
        return nominatimGate().then(function () {
          return fetchJson('https://nominatim.openstreetmap.org/search?format=jsonv2&addressdetails=1&limit=6&countrycodes=in&q=' + encodeURIComponent(q));
        }).then(normalizeNominatim).catch(function () { return []; });
      }).then(function (results) { searchCache[key] = results; return results; });
  }
  function reverseGeocode(lat, lng) {
    if (!validCoords(lat, lng)) return Promise.resolve('');
    var key = Number(lat).toFixed(5) + ',' + Number(lng).toFixed(5);
    if (reverseCache[key] != null) return Promise.resolve(reverseCache[key]);
    return nominatimGate().then(function () {
      return fetchJson('https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=' + encodeURIComponent(lat) + '&lon=' + encodeURIComponent(lng));
    }).then(function (r) {
      var addr = (r && r.display_name) || '';
      reverseCache[key] = addr;
      return addr;
    }).catch(function () { return ''; });
  }
  /* Short Google links: resolve server-side via Edge Function (deploy:
     supabase/functions/resolve-map-link). Graceful null if not deployed. */
  function resolveMapLink(link) {
    var coords = parseCoordsFromLink(link);
    if (coords) return Promise.resolve({ latitude: coords.lat, longitude: coords.lng, google_location_link: link, google_place_id: extractPlaceId(link) });
    if (!isShortGoogleLink(link)) return Promise.resolve(null);
    return fetch(SUPABASE_URL + '/functions/v1/resolve-map-link', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', apikey: SUPABASE_KEY, Authorization: 'Bearer ' + SUPABASE_KEY },
      body: JSON.stringify({ url: link })
    }).then(function (r) { if (!r.ok) throw new Error('HTTP ' + r.status); return r.json(); })
      .then(function (r) {
        if (r && validCoords(r.latitude, r.longitude)) {
          return { latitude: Number(r.latitude), longitude: Number(r.longitude),
            google_location_link: r.resolved_url || link, google_place_id: r.google_place_id || extractPlaceId(r.resolved_url || '') };
        }
        return null;
      }).catch(function () { return null; });
  }
  function currentLocationValue(lat, lng, accuracy) {
    return { latitude: Number(lat), longitude: Number(lng), google_place_id: null,
      location_source: 'current_location', google_location_link: buildGoogleLink(lat, lng, null),
      accuracy: Number.isFinite(Number(accuracy)) ? Number(accuracy) : null };
  }
  function geolocationErrorMessage(err) {
    if (err && err.code === 1) return 'Location permission denied. Allow location in browser settings, or search / paste a Google Maps link / type the address manually.';
    if (err && err.code === 3) return 'Getting current location timed out. Try again outdoors, or search / paste a Google Maps link / type the address manually.';
    return 'Could not get current location. Search, paste a Google Maps link, or type the address manually.';
  }
  var SITE_SETTINGS_URL = 'chrome://settings/content/siteDetails?site=https%3A%2F%2Faquanic.space';
  /* What to do when the Add-address popup opens, by permission state:
     prompt/unknown -> ask immediately (browser prompt); granted -> wait for
     the button; denied -> show allow-location help, never re-prompt. */
  function permissionAction(state) {
    if (state === 'denied') return 'help';
    if (state === 'granted') return 'wait';
    return 'ask';
  }
  function getCurrentLocation(geo) {
    return new Promise(function (resolve, reject) {
      if (!geo || !geo.getCurrentPosition) { reject(new Error('Location is not supported on this device. Search, paste a Google Maps link, or type the address manually.')); return; }
      geo.getCurrentPosition(function (pos) {
        var c = (pos && pos.coords) || {};
        if (!validCoords(c.latitude, c.longitude)) { reject(new Error(geolocationErrorMessage())); return; }
        resolve(currentLocationValue(c.latitude, c.longitude, c.accuracy));
      }, function (err) { var e = new Error(geolocationErrorMessage(err)); e.code = err && err.code; reject(e); },
      { enableHighAccuracy: true, timeout: 15000, maximumAge: 0 });
    });
  }
  function testFreeSearch(query) {
    return searchPlaces(query || 'Bavdhan Pune').then(function (r) {
      if (!r.length) throw new Error('No results from free search');
      return r;
    });
  }

  /* ---- Leaflet lazy load ---- */
  function loadLeaflet() {
    if (root.L) return Promise.resolve(root.L);
    if (leafletPromise) return leafletPromise;
    leafletPromise = new Promise(function (resolve, reject) {
      if (typeof document === 'undefined') { reject(new Error('No document')); return; }
      var css = document.createElement('link');
      css.rel = 'stylesheet';
      css.href = 'https://unpkg.com/leaflet@1.9.4/dist/leaflet.css';
      css.integrity = 'sha256-p4NxAoJBhIIN+hmNHrzRCf9tD/miZyoHS5obTRR9BMY=';
      css.crossOrigin = '';
      document.head.appendChild(css);
      var s = document.createElement('script');
      s.src = 'https://unpkg.com/leaflet@1.9.4/dist/leaflet.js';
      s.integrity = 'sha256-20nQCchB9co0qIjJZRGuk2/Z9VM+kNiyxNV1lvTlZBo=';
      s.crossOrigin = '';
      s.onload = function () { root.L ? resolve(root.L) : reject(new Error('Leaflet failed to load')); };
      s.onerror = function () { reject(new Error('Leaflet failed to load')); };
      document.head.appendChild(s);
    });
    leafletPromise.catch(function () { leafletPromise = null; });
    return leafletPromise;
  }
  function addTiles(L, map) {
    L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
      maxZoom: 19,
      attribution: '&copy; <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">OpenStreetMap</a> contributors · Search: Photon/Nominatim'
    }).addTo(map);
  }
  function injectCss() {
    if (typeof document === 'undefined' || document.getElementById('aq-maps-css')) return;
    var st = document.createElement('style'); st.id = 'aq-maps-css';
    st.textContent = '.aq-map{border:1.5px solid #cbd5e1;border-radius:14px;padding:10px;background:#fff;display:grid;gap:8px}' +
      '.aq-map-search{display:flex;gap:8px}.aq-map-search input{flex:1;min-height:44px;border:1.5px solid #cbd5e1;border-radius:10px;padding:0 12px;font-size:16px;min-width:0}' +
      '.aq-map-results{display:grid;gap:6px}.aq-map-results button{text-align:left;min-height:40px;padding:8px 12px;border-radius:10px;border:1.5px solid #cbd5e1;background:#f8faff;font:600 13px inherit;cursor:pointer}' +
      '.aq-map-canvas{height:240px;border-radius:10px;border:1px solid #cbd5e1;background:#eef3fb;z-index:1}' +
      '.aq-map-current{width:100%;min-height:54px;padding:12px 16px;border:0;border-radius:12px;background:#2554e8;color:#fff;font:800 16px inherit;cursor:pointer;box-shadow:0 6px 16px rgba(37,84,232,.28);touch-action:manipulation}.aq-map-current:disabled{opacity:.65;cursor:wait}' +
      '.aq-map-or{text-align:center;font-size:12px;font-weight:700;color:#64748b;text-transform:uppercase;letter-spacing:.06em}' +
      '.aq-map-row{display:flex;gap:8px;flex-wrap:wrap}.aq-map-row button,.aq-map-paste button{min-height:40px;padding:0 14px;border-radius:10px;border:1.5px solid #cbd5e1;background:#f8faff;font:600 13px inherit;cursor:pointer}' +
      '.aq-map-paste{display:flex;gap:8px}.aq-map-paste input{flex:1;min-height:40px;border:1.5px solid #cbd5e1;border-radius:10px;padding:0 10px;font-size:16px;min-width:0}' +
      '.aq-map-status{font-size:12.5px;color:#475569;font-weight:600;line-height:1.45}' +
      '.aq-map-help{border:1.5px solid #f59e0b;background:#fffbeb;border-radius:12px;padding:12px;display:grid;gap:8px;font-size:13px;color:#78350f;line-height:1.5}.aq-map-help b{font-size:14px}.aq-map-help ol{margin:0;padding-left:20px;display:grid;gap:2px}' +
      '.aq-map-help input{width:100%;min-height:40px;border:1.5px solid #fcd34d;border-radius:10px;padding:0 10px;font-size:13px;background:#fff;box-sizing:border-box}' +
      '.aq-map-help .aq-map-row button{border-color:#f59e0b;background:#fff;font-weight:700}' +
      '.aq-pin{width:24px;height:24px;border:3px solid #fff;border-radius:50% 50% 50% 0;transform:rotate(-45deg);box-shadow:0 4px 10px rgba(11,18,32,.45);background:#2554e8}' +
      '@media(max-width:640px){.aq-map-canvas{height:220px}}';
    document.head.appendChild(st);
  }
  function el(tag, cls, text) { var n = document.createElement(tag); if (cls) n.className = cls; if (text) n.textContent = text; return n; }
  function pinIcon(L, color) {
    return L.divIcon({ className: '', html: '<div class="aq-pin" style="background:' + (color || '#2554e8') + '"></div>', iconSize: [24, 24], iconAnchor: [12, 24] });
  }

  /* attachPicker({mount,addressEl,linkEl,latEl,lngEl,placeEl,initial,onChange,showPaste}) */
  function attachPicker(opts) {
    opts = opts || {}; injectCss();
    var mount = typeof opts.mount === 'string' ? document.getElementById(opts.mount) : opts.mount;
    if (!mount) return { open: function () {}, getValue: function () { return normalizeValue(opts.initial); }, setValue: function () {}, destroy: function () {} };
    var value = normalizeValue(opts.initial);
    var map = null, marker = null, opened = false, destroyed = false, autoAddress = '', locating = false, permissionState = null;
    var searchTimer = null, reverseTimer = null, searchSeq = 0;
    mount.innerHTML = '';
    var box = el('div', 'aq-map');
    var searchRow = el('div', 'aq-map-search');
    var searchInput = document.createElement('input');
    searchInput.type = 'search'; searchInput.placeholder = 'Search area, street, society or landmark';
    searchInput.setAttribute('aria-label', 'Search location');
    var searchBtn = el('button', '', 'Search'); searchBtn.type = 'button';
    searchRow.append(searchInput, searchBtn);
    var results = el('div', 'aq-map-results');
    var canvas = el('div', 'aq-map-canvas'); canvas.style.display = 'none';
    var row = el('div', 'aq-map-row');
    var currentBtn = el('button', 'aq-map-current', '📍 Use my current location'); currentBtn.type = 'button';
    currentBtn.setAttribute('aria-label', 'Use my current location');
    var helpBox = el('div', 'aq-map-help'); helpBox.style.display = 'none';
    helpBox.setAttribute('role', 'alert');
    var helpTitle = el('b', '', 'Location permission is blocked for this site');
    var helpSteps = document.createElement('ol');
    ['Tap the lock / tune icon beside the address bar (Chrome Android & desktop).',
     'Open Permissions (Site settings) → Location → Allow.',
     'Come back here and tap Retry location below.',
     'Aquanic app instead? Phone Settings → Apps → Aquanic → Permissions → Location → Allow, then Retry.']
      .forEach(function (t) { helpSteps.append(el('li', '', t)); });
    var helpNote = el('div', '', 'A webpage cannot open Chrome settings directly. Copy this link, paste it in a new Chrome tab, set Location to Allow, then Retry:');
    var helpLink = document.createElement('input');
    helpLink.type = 'text'; helpLink.readOnly = true; helpLink.value = SITE_SETTINGS_URL;
    helpLink.setAttribute('aria-label', 'Chrome site settings link');
    helpLink.onclick = function () { helpLink.select(); };
    var helpRow = el('div', 'aq-map-row');
    var copyBtn = el('button', '', 'Copy settings link'); copyBtn.type = 'button';
    var retryBtn = el('button', '', '↻ Retry location'); retryBtn.type = 'button';
    helpRow.append(copyBtn, retryBtn);
    helpBox.append(helpTitle, helpSteps, helpNote, helpLink, helpRow);
    var pasteRow = el('div', 'aq-map-paste');
    var pasteInput = document.createElement('input'); pasteInput.type = 'url'; pasteInput.placeholder = 'Or paste Google Maps link';
    var pasteBtn = el('button', '', 'Use link'); pasteBtn.type = 'button';
    pasteRow.append(pasteInput, pasteBtn);
    var status = el('div', 'aq-map-status', 'Search a place, tap the map, use current location, or paste a Google Maps link. Free map © OpenStreetMap contributors.');
    /* Popup order: 1 current location, 2 search, 3 paste Google link, 4 map pin. */
    box.append(currentBtn, helpBox, el('div', 'aq-map-or', 'or search / paste link'), searchRow, results);
    if (opts.showPaste !== false) box.append(pasteRow);
    box.append(canvas, status);
    mount.append(box);

    function syncFields() {
      if (opts.latEl) opts.latEl.value = value.latitude == null ? '' : value.latitude;
      if (opts.lngEl) opts.lngEl.value = value.longitude == null ? '' : value.longitude;
      if (opts.placeEl) opts.placeEl.value = value.google_place_id || '';
      if (opts.linkEl && value.google_location_link) opts.linkEl.value = value.google_location_link;
      if (opts.addressEl && value.formatted_address) {
        var typed = opts.addressEl.value.trim();
        if (!typed || typed === autoAddress) { opts.addressEl.value = value.formatted_address; autoAddress = value.formatted_address; }
      }
      if (value.latitude != null) status.textContent = '📍 Selected: ' + value.latitude.toFixed(6) + ', ' + value.longitude.toFixed(6) + (value.formatted_address ? ' · ' + value.formatted_address : '') + ' — drag the pin to adjust. Directions will open Google Maps at this exact point.';
      if (opts.onChange) opts.onChange(Object.assign({}, value));
    }
    function setValue(v, pan) {
      value = normalizeValue(Object.assign({}, value, v));
      if (!value.google_location_link && value.latitude != null) value.google_location_link = buildGoogleLink(value.latitude, value.longitude, value.google_place_id);
      syncFields(); placeMarker(pan);
    }
    function placeMarker(pan) {
      if (!map || !root.L || value.latitude == null) return;
      var pos = [value.latitude, value.longitude];
      if (marker) marker.setLatLng(pos);
      else {
        marker = root.L.marker(pos, { draggable: true, icon: pinIcon(root.L), title: 'Delivery location' }).addTo(map);
        marker.on('dragend', function () { var p = marker.getLatLng(); reverse(p.lat, p.lng, 'pin'); });
      }
      if (pan !== false) map.setView(pos, Math.max(map.getZoom(), 16));
    }
    function reverse(lat, lng, source) {
      setValue({ latitude: lat, longitude: lng, google_place_id: null, location_source: source || 'pin', google_location_link: buildGoogleLink(lat, lng, null) }, false);
      clearTimeout(reverseTimer);
      reverseTimer = setTimeout(function () {
        reverseGeocode(lat, lng).then(function (addr) {
          if (destroyed || !addr) return;
          if (value.latitude !== lat || value.longitude !== lng) return;
          setValue({ formatted_address: addr }, false);
        });
      }, 600);
    }
    function showHelp(show) { helpBox.style.display = show ? 'grid' : 'none'; }
    function checkPermission(autoLocate) {
      if (!autoLocate || destroyed) return;
      var done = function (state) {
        if (destroyed) return;
        permissionState = state;
        var action = permissionAction(state);
        if (action === 'ask') requestCurrentLocation();
        else if (action === 'help') {
          showHelp(true);
          status.textContent = 'Location permission denied. Allow location using the steps above, then tap Retry location — or search / paste a Google Maps link / type the address manually. Saving is not blocked.';
        } else {
          showHelp(false);
          if (value.latitude == null) status.textContent = 'Location allowed — tap 📍 Use my current location, or search / paste a Google Maps link.';
        }
      };
      if (navigator.permissions && navigator.permissions.query) {
        navigator.permissions.query({ name: 'geolocation' }).then(function (st) {
          st.onchange = function () { permissionState = st.state; if (st.state === 'granted') showHelp(false); };
          done(st.state);
        }).catch(function () { done(null); });
      } else done(null);
    }
    function open(openOpts) {
      if (destroyed) return;
      var autoLocate = openOpts && openOpts.autoLocate != null ? !!openOpts.autoLocate : !!opts.autoLocate;
      checkPermission(autoLocate);
      if (opened) { if (map) setTimeout(function () { map.invalidateSize(); placeMarker(false); }, 60); return; }
      opened = true;
      canvas.style.display = 'block';
      loadLeaflet().then(function (L) {
        if (destroyed) return;
        var center = value.latitude != null ? [value.latitude, value.longitude] : [PUNE.lat, PUNE.lng];
        map = L.map(canvas).setView(center, value.latitude != null ? 17 : 12);
        addTiles(L, map);
        map.on('click', function (e) { reverse(e.latlng.lat, e.latlng.lng, 'pin'); });
        placeMarker(false);
        setTimeout(function () { if (map) map.invalidateSize(); }, 60);
        syncFields();
      }).catch(function () {
        canvas.style.display = 'none';
        status.textContent = 'Map could not load — search, paste a Google Maps link, use current location, or type the address manually. Saving is not blocked.';
      });
    }
    function runSearch() {
      var q = searchInput.value.trim();
      if (q.length < 3) { results.innerHTML = ''; return; }
      var seq = ++searchSeq;
      status.textContent = 'Searching…';
      searchPlaces(q).then(function (list) {
        if (destroyed || seq !== searchSeq) return;
        results.innerHTML = '';
        if (!list.length) { status.textContent = 'No place found. Try area + city, paste a Google Maps link, or pin the map.'; return; }
        status.textContent = 'Choose the exact place:';
        list.forEach(function (r) {
          var b = el('button', '', '📍 ' + r.label); b.type = 'button';
          b.onclick = function () {
            results.innerHTML = ''; open();
            setValue({ latitude: r.latitude, longitude: r.longitude, formatted_address: r.label, google_place_id: null, location_source: 'search', google_location_link: buildGoogleLink(r.latitude, r.longitude, null) });
          };
          results.append(b);
        });
      });
    }
    searchInput.addEventListener('input', function () {
      clearTimeout(searchTimer);
      searchTimer = setTimeout(runSearch, 550);
    });
    searchBtn.onclick = runSearch;
    function requestCurrentLocation() {
      if (locating || destroyed) return;
      locating = true;
      currentBtn.disabled = true; currentBtn.setAttribute('aria-busy', 'true');
      currentBtn.textContent = '📍 Getting your location…';
      status.textContent = 'Allow location permission if asked. Getting exact GPS location…';
      getCurrentLocation(navigator.geolocation).then(function (loc) {
        if (destroyed) return;
        permissionState = 'granted'; showHelp(false);
        open();
        /* Current location should auto-fill the editable address text. */
        if (opts.addressEl) autoAddress = opts.addressEl.value.trim();
        reverse(loc.latitude, loc.longitude, 'current_location');
        if (loc.accuracy != null) status.textContent = '📍 Current location selected: ' + loc.latitude.toFixed(6) + ', ' + loc.longitude.toFixed(6) + ' · Accuracy ±' + Math.round(loc.accuracy) + ' m — drag the pin to adjust.';
      }).catch(function (err) {
        if (destroyed) return;
        status.textContent = err.message;
        if (err.code === 1) { permissionState = 'denied'; showHelp(true); }
      }).then(function () {
        locating = false;
        currentBtn.disabled = false; currentBtn.removeAttribute('aria-busy');
        currentBtn.textContent = '📍 Use my current location';
      });
    }
    currentBtn.onclick = requestCurrentLocation;
    retryBtn.onclick = requestCurrentLocation;
    copyBtn.onclick = function () {
      var copied = function () { status.textContent = 'Settings link copied. Paste it in a new Chrome tab, set Location to Allow, then tap Retry location.'; };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(SITE_SETTINGS_URL).then(copied).catch(function () { helpLink.select(); document.execCommand && document.execCommand('copy'); copied(); });
      } else { helpLink.select(); document.execCommand && document.execCommand('copy'); copied(); }
    };
    function useLink(link) {
      link = String(link || '').trim();
      if (!link) return;
      status.textContent = 'Reading location from link…';
      resolveMapLink(link).then(function (r) {
        if (destroyed) return;
        if (!r) {
          setValue({ google_location_link: link, google_place_id: extractPlaceId(link), location_source: 'google_link' }, false);
          status.textContent = isShortGoogleLink(link)
            ? 'Short link saved, but its exact pin could not be read yet. Open it in Google Maps, copy the full link and paste again — or search/pin here. Saving is not blocked.'
            : 'That link has no coordinates we can read. Link saved as typed — search or pin for exact latitude/longitude. Saving is not blocked.';
          return;
        }
        open();
        var addressWasEmpty = !opts.addressEl || !opts.addressEl.value.trim() || opts.addressEl.value.trim() === autoAddress;
        setValue({ latitude: r.latitude, longitude: r.longitude, google_place_id: r.google_place_id || null, location_source: 'google_link', google_location_link: link });
        if (addressWasEmpty) {
          reverseGeocode(r.latitude, r.longitude).then(function (addr) {
            if (!destroyed && addr && value.latitude === r.latitude) setValue({ formatted_address: addr }, false);
          });
        }
      });
    }
    pasteBtn.onclick = function () { useLink(pasteInput.value.trim() || (opts.linkEl ? opts.linkEl.value.trim() : '')); };
    if (opts.linkEl) opts.linkEl.addEventListener('change', function () { useLink(opts.linkEl.value); });
    function reset(v) {
      /* Replace (not merge) — popup Cancel/Add-new must drop draft coords. */
      value = normalizeValue(v);
      autoAddress = value.formatted_address || '';
      searchInput.value = ''; pasteInput.value = value.google_location_link || '';
      results.innerHTML = ''; showHelp(false);
      if (opts.addressEl) opts.addressEl.value = value.formatted_address || '';
      if (marker && value.latitude == null) { marker.remove(); marker = null; }
      if (value.latitude == null) status.textContent = 'Search a place, paste a Google Maps link, tap the map, use current location, or type the address manually. Free map © OpenStreetMap contributors.';
      syncFields(); placeMarker();
    }
    syncFields();
    return {
      open: open,
      getValue: function () { return Object.assign({}, value); },
      setValue: function (v) { setValue(v); },
      reset: reset,
      destroy: function () { destroyed = true; if (map) map.remove(); mount.innerHTML = ''; }
    };
  }

  /* Live map for Map.html (Leaflet pins/popups). */
  function createMap(canvas, opts) {
    opts = opts || {}; injectCss();
    return loadLeaflet().then(function (L) {
      var center = opts.center || PUNE;
      var map = L.map(canvas).setView([center.lat, center.lng], opts.zoom || 12);
      addTiles(L, map);
      var layer = L.layerGroup().addTo(map);
      var markers = [];
      return {
        map: map,
        clear: function () { layer.clearLayers(); markers = []; },
        addMarker: function (pos, o) {
          o = o || {};
          var marker = L.marker([pos.lat, pos.lng], { icon: pinIcon(L, o.color), title: o.title || '' }).addTo(layer);
          marker.__orderId = o.id;
          if (o.popupHtml) marker.bindPopup(o.popupHtml);
          if (o.tooltipHtml) marker.bindTooltip(o.tooltipHtml);
          marker.on('click', function () { if (o.onClick) o.onClick(); });
          markers.push(marker); return marker;
        },
        focus: function (pos, popupHtml, id) {
          map.setView([pos.lat, pos.lng], Math.max(map.getZoom(), 15));
          var m = markers.find(function (x) { return String(x.__orderId) === String(id); });
          if (m) { if (popupHtml) m.setPopupContent(popupHtml); m.openPopup(); }
        },
        fit: function (points) {
          if (!points.length) return;
          if (points.length === 1) { map.setView([points[0].lat, points[0].lng], 15); return; }
          map.fitBounds(points.map(function (p) { return [p.lat, p.lng]; }), { padding: [40, 40] });
        },
        resize: function () { map.invalidateSize(); }
      };
    });
  }
  /* Post-order: persist picked coords/link onto the order's address row.
     Migration-009 RPC first, then direct update fallbacks. Never throws. */
  function persistOrderLocation(db, orderId, v) {
    v = normalizeValue(v);
    if (!db || !orderId || v.latitude == null) return Promise.resolve(false);
    var payload = { latitude: v.latitude, longitude: v.longitude, google_location_link: v.google_location_link || buildGoogleLink(v.latitude, v.longitude, v.google_place_id), google_place_id: v.google_place_id, location_source: v.location_source };
    return db.rpc('set_order_address_location', { p_order_id: Number(orderId), p_latitude: payload.latitude, p_longitude: payload.longitude, p_google_location_link: payload.google_location_link, p_google_place_id: payload.google_place_id, p_location_source: payload.location_source })
      .then(function (r) { if (!r.error) return true; throw r.error; })
      .catch(function () {
        return db.from('orders').select('address_id').eq('order_id', orderId).maybeSingle().then(function (r) {
          var aid = r.data && r.data.address_id;
          if (!aid) return false;
          var attempts = [payload,
            { latitude: payload.latitude, longitude: payload.longitude, google_location_link: payload.google_location_link },
            { latitude: payload.latitude, longitude: payload.longitude }];
          var chain = Promise.resolve(false);
          attempts.forEach(function (p) {
            chain = chain.then(function (done) {
              if (done) return true;
              return db.from('customer_addresses').update(p).eq('address_id', aid).then(function (u) { return !u.error; });
            });
          });
          return chain;
        });
      }).catch(function () { return false; });
  }

  var api = { PUNE: PUNE, validCoords: validCoords, parseCoordsFromLink: parseCoordsFromLink, isShortGoogleLink: isShortGoogleLink,
    extractPlaceId: extractPlaceId, buildGoogleLink: buildGoogleLink, directionsUrl: directionsUrl, normalizeValue: normalizeValue,
    normalizePhoton: normalizePhoton, normalizeNominatim: normalizeNominatim, searchPlaces: searchPlaces,
    reverseGeocode: reverseGeocode, resolveMapLink: resolveMapLink, testFreeSearch: testFreeSearch,
    currentLocationValue: currentLocationValue, geolocationErrorMessage: geolocationErrorMessage, getCurrentLocation: getCurrentLocation,
    SITE_SETTINGS_URL: SITE_SETTINGS_URL, permissionAction: permissionAction,
    loadLeaflet: loadLeaflet, attachPicker: attachPicker, createMap: createMap, persistOrderLocation: persistOrderLocation };
  root.AquanicMaps = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof window !== 'undefined' ? window : globalThis);
