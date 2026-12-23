/* Aquanic Google Maps shared picker (Places API New + Maps JS + Geocoding).
   Browser key is NOT secret: restrict it in Google Cloud by website referrer
   (aquanic.space, www.aquanic.space, localhost) + API (Maps JS, Places New,
   Geocoding). Key/Map ID live in app_settings, edited in Settings > Google Maps.
   No key / auth failure => manual address + paste-link + current-location still work. */
(function (root) {
  'use strict';
  var SUPABASE_URL = 'https://pldwrbjolcytodqedrqc.supabase.co';
  var SUPABASE_KEY = 'sb_publishable_NvlCKo8LQFIi74V0FPgZ_Q_qT40YS77';
  var PUNE = { lat: 18.5204, lng: 73.8567 };
  var configPromise = null, loadPromise = null, authFailed = false;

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
      new RegExp('[?&]mlat=' + num + '&mlon=' + num, 'i'),
      new RegExp('[?&]mlon=' + num + '&mlat=' + num, 'i'),
      new RegExp('@' + num + ',\\s*' + num),
      new RegExp('!3d' + num + '!4d' + num),
      new RegExp('[?&](?:q|query|destination|ll|center)=' + num + '[,;~ ]+' + num, 'i')
    ];
    for (var i = 0; i < patterns.length; i++) {
      var m = s.match(patterns[i]);
      if (m) {
        var lat = Number(i === 1 ? m[2] : m[1]), lng = Number(i === 1 ? m[1] : m[2]);
        if (validCoords(lat, lng)) return { lat: lat, lng: lng };
      }
    }
    return null;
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
      google_location_link: link || (has ? buildGoogleLink(lat, lng, placeId) : ''),
      formatted_address: v.formatted_address || v.address || '',
      address_components: v.address_components || null
    };
  }
  function settingText(v) {
    if (v == null) return '';
    if (typeof v === 'string') return v.trim();
    if (typeof v === 'object' && typeof v.value === 'string') return v.value.trim();
    return String(v).trim();
  }
  function getConfig(force) {
    if (root.AQUANIC_MAPS_CONFIG && root.AQUANIC_MAPS_CONFIG.key) {
      return Promise.resolve({ key: String(root.AQUANIC_MAPS_CONFIG.key).trim(), mapId: String(root.AQUANIC_MAPS_CONFIG.mapId || '').trim() });
    }
    if (configPromise && !force) return configPromise;
    configPromise = fetch(SUPABASE_URL + '/rest/v1/app_settings?select=setting_key,setting_value&setting_key=in.(google_maps_browser_key,google_maps_map_id)', {
      headers: { apikey: SUPABASE_KEY, Authorization: 'Bearer ' + SUPABASE_KEY }
    }).then(function (r) { if (!r.ok) throw new Error('settings ' + r.status); return r.json(); })
      .then(function (rows) {
        var out = { key: '', mapId: '' };
        (rows || []).forEach(function (r) {
          if (r.setting_key === 'google_maps_browser_key') out.key = settingText(r.setting_value);
          if (r.setting_key === 'google_maps_map_id') out.mapId = settingText(r.setting_value);
        });
        return out;
      }).catch(function () { return { key: '', mapId: '' }; });
    return configPromise;
  }
  function loadGoogle(override) {
    if (root.google && root.google.maps && root.google.maps.importLibrary) return Promise.resolve(root.google);
    if (loadPromise && !override) return loadPromise;
    loadPromise = (override ? Promise.resolve(override) : getConfig()).then(function (cfg) {
      if (!cfg.key) { var e = new Error('Google Maps key not set in Settings'); e.code = 'NO_KEY'; throw e; }
      root.__aquanicMapsConfig = cfg;
      return new Promise(function (resolve, reject) {
        var prevAuth = root.gm_authFailure;
        root.gm_authFailure = function () { authFailed = true; if (prevAuth) prevAuth(); };
        var s = document.createElement('script');
        s.src = 'https://maps.googleapis.com/maps/api/js?key=' + encodeURIComponent(cfg.key) +
          '&libraries=places,marker,geocoding&loading=async&v=weekly&language=en&region=IN';
        s.async = true;
        s.onload = function () {
          if (authFailed) { var e = new Error('Google Maps key rejected (check referrer/API restrictions)'); e.code = 'AUTH'; reject(e); return; }
          resolve(root.google);
        };
        s.onerror = function () { var e = new Error('Google Maps failed to load'); e.code = 'LOAD'; reject(e); };
        document.head.appendChild(s);
      });
    });
    loadPromise.catch(function () { loadPromise = null; });
    return loadPromise;
  }
  function injectCss() {
    if (typeof document === 'undefined' || document.getElementById('aq-maps-css')) return;
    var st = document.createElement('style'); st.id = 'aq-maps-css';
    st.textContent = '.aq-map{border:1.5px solid #cbd5e1;border-radius:14px;padding:10px;background:#fff;display:grid;gap:8px}' +
      '.aq-map-search{min-height:44px}.aq-map-search gmp-place-autocomplete{width:100%}' +
      '.aq-map-canvas{height:240px;border-radius:10px;border:1px solid #cbd5e1;background:#eef3fb}' +
      '.aq-map-row{display:flex;gap:8px;flex-wrap:wrap}.aq-map-row button{min-height:40px;padding:0 14px;border-radius:10px;border:1.5px solid #cbd5e1;background:#f8faff;font:600 13px inherit;cursor:pointer}' +
      '.aq-map-paste{display:flex;gap:8px}.aq-map-paste input{flex:1;min-height:40px;border:1.5px solid #cbd5e1;border-radius:10px;padding:0 10px;font-size:16px;min-width:0}' +
      '.aq-map-status{font-size:12.5px;color:#475569;font-weight:600;line-height:1.45}' +
      '@media(max-width:640px){.aq-map-canvas{height:220px}}';
    document.head.appendChild(st);
  }
  function el(tag, cls, text) { var n = document.createElement(tag); if (cls) n.className = cls; if (text) n.textContent = text; return n; }

  /* attachPicker({mount,addressEl,linkEl,latEl,lngEl,placeEl,initial,onChange,showPaste})
     Returns {open,getValue,setValue,destroy}. Never throws to caller. */
  function attachPicker(opts) {
    opts = opts || {}; injectCss();
    var mount = typeof opts.mount === 'string' ? document.getElementById(opts.mount) : opts.mount;
    if (!mount) return { open: function () {}, getValue: function () { return normalizeValue(opts.initial); }, setValue: function () {}, destroy: function () {} };
    var value = normalizeValue(opts.initial);
    var map = null, marker = null, opened = false, destroyed = false, autoAddress = '';
    mount.innerHTML = '';
    var box = el('div', 'aq-map');
    var searchHost = el('div', 'aq-map-search');
    var canvas = el('div', 'aq-map-canvas'); canvas.style.display = 'none';
    var row = el('div', 'aq-map-row');
    var currentBtn = el('button', '', '◎ Current location'); currentBtn.type = 'button';
    var pasteRow = el('div', 'aq-map-paste');
    var pasteInput = document.createElement('input'); pasteInput.type = 'url'; pasteInput.placeholder = 'Or paste Google Maps link';
    var pasteBtn = el('button', '', 'Use link'); pasteBtn.type = 'button';
    pasteRow.append(pasteInput, pasteBtn);
    var status = el('div', 'aq-map-status', 'Search a place, tap the map, use current location, or paste a Google Maps link.');
    row.append(currentBtn);
    box.append(searchHost, canvas, row);
    if (opts.showPaste !== false) box.append(pasteRow);
    box.append(status);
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
      if (value.latitude != null) status.textContent = '📍 Selected: ' + value.latitude.toFixed(6) + ', ' + value.longitude.toFixed(6) + (value.formatted_address ? ' · ' + value.formatted_address : '') + ' — drag the pin to adjust.';
      if (opts.onChange) opts.onChange(Object.assign({}, value));
    }
    function setValue(v, pan) {
      value = normalizeValue(Object.assign({}, value, v));
      if (!value.google_location_link && value.latitude != null) value.google_location_link = buildGoogleLink(value.latitude, value.longitude, value.google_place_id);
      syncFields(); placeMarker(pan);
    }
    function markerPos() {
      if (!marker) return null;
      var p = marker.position || (marker.getPosition && marker.getPosition());
      if (!p) return null;
      return { lat: typeof p.lat === 'function' ? p.lat() : Number(p.lat), lng: typeof p.lng === 'function' ? p.lng() : Number(p.lng) };
    }
    function placeMarker(pan) {
      if (!map || value.latitude == null || !root.google) return;
      var pos = { lat: value.latitude, lng: value.longitude };
      if (marker) { if ('position' in marker) marker.position = pos; else if (marker.setPosition) marker.setPosition(pos); }
      else {
        var cfg = root.__aquanicMapsConfig || {};
        if (cfg.mapId && root.google.maps.marker && root.google.maps.marker.AdvancedMarkerElement) {
          marker = new root.google.maps.marker.AdvancedMarkerElement({ map: map, position: pos, gmpDraggable: true, title: 'Delivery location' });
          marker.addListener('dragend', function () { var p = markerPos(); if (p) reverse(p.lat, p.lng); });
        } else {
          marker = new root.google.maps.Marker({ map: map, position: pos, draggable: true, title: 'Delivery location' });
          marker.addListener('dragend', function () { var p = markerPos(); if (p) reverse(p.lat, p.lng); });
        }
      }
      if (pan !== false) { map.panTo(pos); if (map.getZoom() < 16) map.setZoom(17); }
    }
    function reverse(lat, lng) {
      setValue({ latitude: lat, longitude: lng, google_place_id: null, google_location_link: buildGoogleLink(lat, lng, null) }, false);
      if (!root.google || !root.google.maps.Geocoder) return;
      new root.google.maps.Geocoder().geocode({ location: { lat: lat, lng: lng } }, function (results, st) {
        if (destroyed || st !== 'OK' || !results || !results[0]) return;
        setValue({ latitude: lat, longitude: lng, google_place_id: results[0].place_id || null,
          formatted_address: results[0].formatted_address || '', address_components: results[0].address_components || null,
          google_location_link: buildGoogleLink(lat, lng, results[0].place_id) }, false);
      });
    }
    function fallback(msg) {
      canvas.style.display = 'none';
      status.textContent = (msg || 'Map search unavailable — type the address manually, paste a Google Maps link, or use current location.') + ' Saving is not blocked.';
    }
    function open() {
      if (opened || destroyed) return; opened = true;
      canvas.style.display = 'block';
      loadGoogle().then(function (google) {
        return Promise.all([google.maps.importLibrary('maps'), google.maps.importLibrary('places'), google.maps.importLibrary('marker'), google.maps.importLibrary('geocoding')]);
      }).then(function (libs) {
        if (destroyed) return;
        var cfg = root.__aquanicMapsConfig || {};
        var center = value.latitude != null ? { lat: value.latitude, lng: value.longitude } : PUNE;
        var mapOpts = { center: center, zoom: value.latitude != null ? 17 : 12, streetViewControl: false, mapTypeControl: false, fullscreenControl: false };
        if (cfg.mapId) mapOpts.mapId = cfg.mapId;
        map = new libs[0].Map(canvas, mapOpts);
        map.addListener('click', function (e) { if (e.latLng) reverse(e.latLng.lat(), e.latLng.lng()); });
        var pac = new libs[1].PlaceAutocompleteElement({
          includedRegionCodes: ['in'],
          locationBias: { center: PUNE, radius: 30000 }
        });
        pac.setAttribute('placeholder', 'Search area, street, society or landmark');
        pac.addEventListener('gmp-select', function (event) {
          var prediction = event.placePrediction;
          if (!prediction) return;
          var place = prediction.toPlace();
          place.fetchFields({ fields: ['id', 'formattedAddress', 'location', 'addressComponents'] }).then(function () {
            if (!place.location) return;
            var lat = place.location.lat(), lng = place.location.lng();
            setValue({ latitude: lat, longitude: lng, google_place_id: place.id || null,
              formatted_address: place.formattedAddress || '', address_components: place.addressComponents || null,
              google_location_link: buildGoogleLink(lat, lng, place.id) });
          }).catch(function () { status.textContent = 'Could not load that place. Try again or pin the map.'; });
        });
        searchHost.innerHTML = ''; searchHost.append(pac);
        placeMarker(false);
        syncFields();
      }).catch(function (e) { fallback(e && e.code === 'NO_KEY' ? 'Google Maps key not set yet (Settings → Google Maps).' : null); });
    }
    currentBtn.onclick = function () {
      if (!navigator.geolocation) { status.textContent = 'Location is not supported on this device.'; return; }
      currentBtn.disabled = true; currentBtn.textContent = 'Locating…';
      navigator.geolocation.getCurrentPosition(function (pos) {
        currentBtn.disabled = false; currentBtn.textContent = '◎ Current location';
        open(); reverse(pos.coords.latitude, pos.coords.longitude);
      }, function () {
        currentBtn.disabled = false; currentBtn.textContent = '◎ Current location';
        status.textContent = 'Could not get current location. Search, paste a link, or type the address.';
      }, { enableHighAccuracy: true, timeout: 15000, maximumAge: 0 });
    };
    pasteBtn.onclick = function () {
      var link = pasteInput.value.trim() || (opts.linkEl ? opts.linkEl.value.trim() : '');
      var coords = parseCoordsFromLink(link);
      if (!coords) { status.textContent = 'That link has no coordinates we can read (short links need opening in Google Maps first). Search or pin instead — the link will still be saved as typed.'; if (link) setValue({ google_location_link: link, google_place_id: extractPlaceId(link) }, false); return; }
      open();
      setValue({ latitude: coords.lat, longitude: coords.lng, google_place_id: extractPlaceId(link), google_location_link: link });
      reverse(coords.lat, coords.lng);
    };
    if (opts.linkEl) opts.linkEl.addEventListener('change', function () {
      var coords = parseCoordsFromLink(opts.linkEl.value);
      if (coords) setValue({ latitude: coords.lat, longitude: coords.lng, google_place_id: extractPlaceId(opts.linkEl.value), google_location_link: opts.linkEl.value.trim() });
    });
    syncFields();
    return {
      open: open,
      getValue: function () { return Object.assign({}, value); },
      setValue: function (v) { setValue(v); },
      destroy: function () { destroyed = true; mount.innerHTML = ''; }
    };
  }

  /* Simple map for Map.html. Returns promise of controller or rejects (no key). */
  function createMap(canvas, opts) {
    opts = opts || {}; injectCss();
    return loadGoogle().then(function (google) {
      return Promise.all([google.maps.importLibrary('maps'), google.maps.importLibrary('marker')]).then(function (libs) {
        var cfg = root.__aquanicMapsConfig || {};
        var mapOpts = { center: opts.center || PUNE, zoom: opts.zoom || 12, streetViewControl: false, mapTypeControl: false };
        if (cfg.mapId) mapOpts.mapId = cfg.mapId;
        var map = new libs[0].Map(canvas, mapOpts);
        var info = new google.maps.InfoWindow();
        var markers = [];
        return {
          map: map,
          clear: function () { markers.forEach(function (m) { m.map = null; if (m.setMap) m.setMap(null); }); markers = []; info.close(); },
          addMarker: function (pos, o) {
            o = o || {}; var marker;
            if (cfg.mapId && libs[1].AdvancedMarkerElement) {
              var pin = null;
              if (libs[1].PinElement && o.color) pin = new libs[1].PinElement({ background: o.color, borderColor: o.color, glyphColor: '#fff' });
              marker = new libs[1].AdvancedMarkerElement({ map: map, position: pos, title: o.title || '', content: pin || undefined });
            } else {
              marker = new google.maps.Marker({ map: map, position: pos, title: o.title || '' });
            }
            marker.__orderId = o.id;
            marker.addListener('click', function () {
              if (o.onClick) o.onClick();
              if (o.popupHtml) { info.setContent(o.popupHtml); info.open({ map: map, anchor: marker }); }
            });
            markers.push(marker); return marker;
          },
          focus: function (pos, popupHtml, id) {
            map.panTo(pos); if (map.getZoom() < 15) map.setZoom(15);
            var m = markers.find(function (x) { return String(x.__orderId) === String(id); });
            if (m && popupHtml) { info.setContent(popupHtml); info.open({ map: map, anchor: m }); }
          },
          fit: function (points) {
            if (!points.length) return;
            if (points.length === 1) { map.setCenter(points[0]); map.setZoom(15); return; }
            var b = new google.maps.LatLngBounds();
            points.forEach(function (p) { b.extend(p); });
            map.fitBounds(b, 40);
          },
          resize: function () { google.maps.event.trigger(map, 'resize'); }
        };
      });
    });
  }
  function testKey(key, mapId) {
    return loadGoogle({ key: String(key || '').trim(), mapId: String(mapId || '').trim() })
      .then(function (google) { return google.maps.importLibrary('places'); })
      .then(function () { return true; });
  }
  /* Post-order: persist picked location onto the order's address row.
     Tries migration-009 RPC first, then direct update, then without place_id.
     Never throws: order is already saved. */
  function persistOrderLocation(db, orderId, v) {
    v = normalizeValue(v);
    if (!db || !orderId || v.latitude == null) return Promise.resolve(false);
    var payload = { latitude: v.latitude, longitude: v.longitude, google_location_link: v.google_location_link || buildGoogleLink(v.latitude, v.longitude, v.google_place_id), google_place_id: v.google_place_id };
    return db.rpc('set_order_address_location', { p_order_id: Number(orderId), p_latitude: payload.latitude, p_longitude: payload.longitude, p_google_location_link: payload.google_location_link, p_google_place_id: payload.google_place_id })
      .then(function (r) { if (!r.error) return true; throw r.error; })
      .catch(function () {
        return db.from('orders').select('address_id').eq('order_id', orderId).maybeSingle().then(function (r) {
          var aid = r.data && r.data.address_id;
          if (!aid) return false;
          return db.from('customer_addresses').update(payload).eq('address_id', aid).then(function (u) {
            if (!u.error) return true;
            var p2 = Object.assign({}, payload); delete p2.google_place_id;
            return db.from('customer_addresses').update(p2).eq('address_id', aid).then(function (u2) { return !u2.error; });
          });
        });
      }).catch(function () { return false; });
  }

  var api = { PUNE: PUNE, validCoords: validCoords, parseCoordsFromLink: parseCoordsFromLink, extractPlaceId: extractPlaceId,
    buildGoogleLink: buildGoogleLink, normalizeValue: normalizeValue, getConfig: getConfig, loadGoogle: loadGoogle,
    attachPicker: attachPicker, createMap: createMap, testKey: testKey, persistOrderLocation: persistOrderLocation };
  root.AquanicMaps = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof window !== 'undefined' ? window : globalThis);
