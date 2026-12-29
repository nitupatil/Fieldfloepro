/* Aquanic exact bottom menu on every ERP page — same as Customers/Delivery:
   Overview | Orders | raised orange Create | Customers | More.
   Replaces each page's own differing bottom nav (hidden by aquanic-menu.css)
   and wires More to the sidebar drawer. No business logic. */
(function () {
  if (!document.body || !document.body.classList.contains('aq-shell')) return;
  if (document.body.classList.contains('aq-transitions')) return; /* Delivery: own nav */
  var page = (location.pathname.split('/').pop() || '').replace(/\.html$/i, '').toLowerCase();
  var svg = function (inner) {
    return '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + inner + '</svg>';
  };
  var TABS = [
    { href: 'Dashboard', label: 'Overview', icon: svg('<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>') },
    { href: 'Orders', label: 'Orders', icon: svg('<path d="M3 7h11v8H3z"/><path d="M14 10h4l3 3v2h-7z"/><circle cx="7" cy="17.5" r="1.8"/><circle cx="17" cy="17.5" r="1.8"/>') },
    { href: 'POS', label: 'Create', fab: true, icon: svg('<path d="M12 5v14M5 12h14"/>') },
    { href: 'Customers', label: 'Customers', icon: svg('<circle cx="9" cy="8" r="3.5"/><path d="M3.5 20c.6-3.2 2.8-5 5.5-5s4.9 1.8 5.5 5"/><path d="M16 5.2a3.5 3.5 0 0 1 0 5.9M17.8 15.4c1.5.7 2.5 2.2 2.8 4.6"/>') }
  ];
  function build() {
    if (document.querySelector('.aq-exact-nav')) return;
    var nav = document.createElement('nav');
    nav.className = 'cu-bottomnav aq-exact-nav';
    nav.setAttribute('aria-label', 'Primary');
    nav.innerHTML = TABS.map(function (t) {
      var active = page === t.href.toLowerCase();
      if (t.fab) return '<a href="' + t.href + '" class="cu-tab-fab' + (active ? ' active' : '') + '" aria-label="Create order"><span class="cu-fab">' + t.icon + '</span><span>' + t.label + '</span></a>';
      return '<a href="' + t.href + '"' + (active ? ' class="active" aria-current="page"' : '') + '>' + t.icon + '<span>' + t.label + '</span></a>';
    }).join('') + '<button type="button" id="aqExactMore" aria-expanded="false">' +
      svg('<circle cx="5" cy="12" r="1.4" fill="currentColor"/><circle cx="12" cy="12" r="1.4" fill="currentColor"/><circle cx="19" cy="12" r="1.4" fill="currentColor"/>') +
      '<span>More</span></button>';
    document.body.appendChild(nav);
    nav.querySelector('#aqExactMore').addEventListener('click', function () { setDrawer(!drawerOpen()); });
    nav.addEventListener('click', function (e) {
      var tab = e.target.closest('a');
      if (tab) { nav.querySelectorAll('.active').forEach(function (el) { el.classList.remove('active'); }); tab.classList.add('active'); }
    });
  }
  function sidebar() { return document.querySelector('.sidebar'); }
  function overlay() {
    return document.getElementById('mobileOverlay') || document.getElementById('overlay') ||
      document.getElementById('ffMenuShade') || document.querySelector('.mobile-overlay,.ff-menu-shade,.overlay');
  }
  function drawerOpen() {
    var sb = sidebar();
    return !!sb && (sb.classList.contains('mobile-open') || sb.classList.contains('open'));
  }
  function setDrawer(open) {
    var sb = sidebar(); if (!sb) return;
    sb.classList.toggle('mobile-open', open);
    sb.classList.toggle('open', open);
    sb.classList.remove('collapsed');
    var ov = overlay(); if (ov) ov.classList.toggle('show', open);
    var btn = document.getElementById('aqExactMore');
    if (btn) btn.setAttribute('aria-expanded', open ? 'true' : 'false');
  }
  function ensureClose() {
    var sb = sidebar(); if (!sb || sb.querySelector('.aq-menu-x')) return;
    var x = document.createElement('button');
    x.type = 'button'; x.className = 'aq-menu-x'; x.textContent = '✕';
    x.setAttribute('aria-label', 'Close menu');
    x.addEventListener('click', function () { setDrawer(false); });
    sb.insertBefore(x, sb.firstChild);
  }
  build(); ensureClose();
  var ov = overlay();
  if (ov) ov.addEventListener('click', function () { setDrawer(false); });
  document.addEventListener('keydown', function (e) { if (e.key === 'Escape') setDrawer(false); });
  /* Some pages re-create their own nav via MutationObserver; ours stays,
     theirs is display:none in aquanic-menu.css. Re-add ours if removed. */
  new MutationObserver(function () { build(); }).observe(document.body, { childList: true });
})();

/* Employee static QR: click profile/admin name -> own QR + download.
   QR auto-creates server-side on first open (razorpay-qr employee_qr). */
(function () {
  var SUPA = 'https://pldwrbjolcytodqedrqc.supabase.co';
  var KEY = 'sb_publishable_NvlCKo8LQFIi74V0FPgZ_Q_qT40YS77';
  function token() {
    try {
      for (var i = 0; i < localStorage.length; i++) {
        var k = localStorage.key(i);
        if (k && k.indexOf('auth-token') > -1) {
          var v = JSON.parse(localStorage.getItem(k));
          var t = v && (v.access_token || (v.currentSession && v.currentSession.access_token) || (v.session && v.session.access_token));
          if (t) return t;
        }
      }
    } catch (e) {}
    return '';
  }
  window.aqEmployeeQr = function (employeeId, employeeName) {
    var old = document.getElementById('aqEmpQrModal'); if (old) old.remove();
    var m = document.createElement('div'); m.id = 'aqEmpQrModal';
    m.style.cssText = 'position:fixed;inset:0;z-index:12000;background:rgba(7,20,38,.62);display:flex;align-items:center;justify-content:center;padding:16px';
    m.innerHTML = '<div style="background:#fff;border-radius:18px;max-width:380px;width:100%;padding:22px;text-align:center;box-shadow:0 24px 60px rgba(0,0,0,.35)">' +
      '<div style="font:800 13px Inter,sans-serif;color:#2554e8;letter-spacing:.08em">AQUANIC · MY QR</div>' +
      '<h3 id="aqEmpQrName" style="margin:6px 0 2px;font:800 22px Inter,sans-serif;color:#0b2233"></h3>' +
      '<p style="margin:0 0 14px;font:600 13px Inter,sans-serif;color:#64748b">Customer scans &amp; enters amount. Payment tallies to this employee.</p>' +
      '<div id="aqEmpQrBox" style="min-height:260px;display:flex;align-items:center;justify-content:center;font:700 14px Inter,sans-serif;color:#475569">Loading QR…</div>' +
      '<div style="display:flex;gap:10px;margin-top:16px"><button id="aqEmpQrDownload" type="button" style="flex:1;height:48px;border:0;border-radius:12px;background:#f97316;color:#fff;font:800 15px Inter,sans-serif;cursor:pointer">⬇ Download QR</button>' +
      '<button id="aqEmpQrClose" type="button" style="flex:1;height:48px;border:1px solid #cbd5e1;border-radius:12px;background:#fff;font:800 15px Inter,sans-serif;cursor:pointer">Close</button></div></div>';
    document.body.appendChild(m);
    m.querySelector('#aqEmpQrName').textContent = employeeName || 'Employee';
    var close = function () { m.remove(); };
    m.querySelector('#aqEmpQrClose').onclick = close;
    m.addEventListener('click', function (e) { if (e.target === m) close(); });
    document.addEventListener('keydown', function esc(e) { if (e.key === 'Escape') { close(); document.removeEventListener('keydown', esc); } });
    var imgUrl = '';
    fetch(SUPA + '/functions/v1/razorpay-qr', { method: 'POST',
      headers: { 'Content-Type': 'application/json', apikey: KEY, Authorization: 'Bearer ' + token() },
      body: JSON.stringify({ action: 'employee_qr', employee_id: employeeId || undefined }) })
      .then(function (r) { return r.json(); })
      .then(function (d) {
        if (d.error) throw new Error(d.error);
        m.querySelector('#aqEmpQrName').textContent = d.employee_name || employeeName || 'Employee';
        imgUrl = d.image_url || '';
        m.querySelector('#aqEmpQrBox').innerHTML = imgUrl
          ? '<img alt="Employee payment QR" src="' + imgUrl + '" style="width:260px;height:260px;object-fit:contain">'
          : 'QR created: ' + (d.qr_id || '');
        m.dataset.qrName = d.employee_name || employeeName || 'employee';
      })
      .catch(function (e) { m.querySelector('#aqEmpQrBox').textContent = e.message || 'Could not load QR'; });
    m.querySelector('#aqEmpQrDownload').onclick = function () {
      if (!imgUrl) return;
      fetch(imgUrl).then(function (r) { return r.blob(); }).then(function (b) {
        var a = document.createElement('a'); a.href = URL.createObjectURL(b);
        a.download = 'Aquanic-QR-' + String(m.dataset.qrName || 'employee').replace(/\s+/g, '-') + '.png';
        a.click(); setTimeout(function () { URL.revokeObjectURL(a.href); }, 2000);
      }).catch(function () { window.open(imgUrl, '_blank'); });
    };
  };
  function myQrBtn(nameEl) {
    var b = document.createElement('button');
    b.type = 'button'; b.className = 'aq-my-qr-btn'; b.textContent = '\u25a6 My QR';
    b.title = 'Show / download my payment QR';
    b.style.cssText = 'display:inline-flex;align-items:center;gap:4px;margin-top:6px;padding:7px 12px;border:0;border-radius:9px;background:#f97316;color:#fff;font:800 12.5px Inter,DM Sans,sans-serif;cursor:pointer;white-space:nowrap';
    b.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); window.aqEmployeeQr(null, nameEl ? nameEl.textContent.trim() : ''); });
    return b;
  }
  function wire() {
    ['userName', 'topAdminName'].forEach(function (id) {
      var el = document.getElementById(id);
      if (!el || el.dataset.aqQr) return;
      el.dataset.aqQr = '1'; el.style.cursor = 'pointer'; el.title = 'My payment QR';
      el.addEventListener('click', function () { window.aqEmployeeQr(null, el.textContent.trim()); });
      /* Visible My QR button right under/next to the profile name */
      if (!el.parentNode.querySelector('.aq-my-qr-btn')) el.parentNode.appendChild(myQrBtn(el));
    });
    /* Sidebar: clear My Profile + My QR entries above profile block */
    var sb = document.querySelector('.sidebar,aside.sidebar');
    if (sb && !sb.querySelector('.aq-my-profile-link')) {
      var wrap = document.createElement('div');
      wrap.style.cssText = 'display:flex;gap:8px;margin:10px 6px 4px';
      wrap.innerHTML = '<a class="aq-my-profile-link" href="MyProfile" style="flex:1;text-align:center;padding:10px 6px;border-radius:10px;background:#eaf0ff;color:#173db8;font:800 13px Inter,DM Sans,sans-serif;text-decoration:none">My Profile</a>' +
        '<button type="button" class="aq-my-qr-btn2" style="flex:1;padding:10px 6px;border:0;border-radius:10px;background:#f97316;color:#fff;font:800 13px Inter,DM Sans,sans-serif;cursor:pointer">\u25a6 My QR</button>';
      wrap.querySelector('.aq-my-qr-btn2').addEventListener('click', function () {
        var n = document.getElementById('userName') || document.getElementById('topAdminName');
        window.aqEmployeeQr(null, n ? n.textContent.trim() : '');
      });
      var prof = sb.querySelector('.profile-mini,.sidebar-bottom');
      if (prof) sb.insertBefore(wrap, prof); else sb.appendChild(wrap);
    }
  }
  wire(); setTimeout(wire, 800); setTimeout(wire, 2500); setInterval(wire, 4000);
})();
