/* ============================================================
   AQUANIC SHARED UI CHROME  (assets/aquanic-ui.js)
   Navigation chrome only: mobile bottom nav, app-bar title,
   drawer toggle (reusing each page's existing sidebar/overlay),
   and page prefetching for instant page changes.
   No data, no Supabase, no business logic, no handler changes.
   ============================================================ */
(function () {
  'use strict';
  var body = document.body;
  if (!body) return;
  /* Clean URLs: hide .html in the address bar without reloading.
     /Dashboard.html -> /Dashboard, /index.html -> /, /shop/index.html -> /shop/ */
  try {
    if (/\.html$/i.test(location.pathname)) {
      var cleanPath = location.pathname.replace(/index\.html$/i, '').replace(/\.html$/i, '');
      history.replaceState(null, '', cleanPath + location.search + location.hash);
    }
  } catch (e) {}
  var page = (location.pathname.split('/').pop() || 'index')
    .replace(/\.html$/i, '').toLowerCase();
  var prefetched = Object.create(null);

  /* ---------- Prefetch internal pages (all page types) ---------- */
  function prefetch(href) {
    if (!href || prefetched[href]) return;
    var url;
    try { url = new URL(href, location.href); } catch (e) { return; }
    if (!/^https?:$/.test(location.protocol)) return;
    if (url.origin !== location.origin) return;
    var lastSeg = url.pathname.split('/').pop() || '';
    if (lastSeg && lastSeg.indexOf('.') !== -1 && !/\.html$/i.test(lastSeg)) return;
    if (url.pathname === location.pathname) return;
    prefetched[href] = true;
    var link = document.createElement('link');
    link.rel = 'prefetch';
    link.as = 'document';
    link.href = url.href;
    document.head.appendChild(link);
  }
  function linkHref(el) {
    var a = el && el.closest ? el.closest('a[href]') : null;
    if (!a || a.target === '_blank' || a.hasAttribute('download')) return null;
    var href = a.getAttribute('href') || '';
    if (!href || href.charAt(0) === '#' || /^(tel|mailto|sms|javascript):/i.test(href)) return null;
    return href;
  }
  ['pointerover', 'touchstart', 'focusin'].forEach(function (type) {
    document.addEventListener(type, function (e) {
      var href = linkHref(e.target);
      if (href) prefetch(href);
    }, { passive: true, capture: true });
  });

  /* Only ERP shell pages get the bottom nav / app-bar title.
     The Delivery page (aq-transitions, has its own #aqBottomNav),
     login and shop pages stop here — transitions + prefetch only. */
  if (!body.classList.contains('aq-shell')) return;
  if (document.getElementById('aqBottomNav')) return;

  var TITLES = {
    'dashboard': 'Overview', 'orders': 'Orders', 'pos': 'Point of sale',
    'customers': 'Customers', 'map': 'Live map', 'inventory': 'Inventory & jars',
    'accounts': 'Accounts', 'reorder': 'Repeated Orders',
    'employeesetup': 'Employees', 'coupons': 'Coupons',
    'reports': 'Reports', 'settings': 'Settings', 'delivery': 'Delivery',
    'whatsapp': 'WhatsApp Centre', 'calendar': 'Settlement Calendar'
  };

  /* ---------- App-bar title (mobile) ---------- */
  var header = document.querySelector('header.topbar, header.top');
  if (header) {
    var crumbStrong = header.querySelector('.crumb strong, .crumb b');
    var titleText = (crumbStrong && crumbStrong.textContent.trim()) ||
      TITLES[page] || document.title.split('|')[0].trim();
    var title = document.createElement('span');
    title.className = 'aq-app-title';
    title.textContent = titleText;
    var left = header.querySelector('.top-left, .left') || header;
    left.appendChild(title);
  }

  /* ---------- Live sync indicator + table polish ---------- */
  if (header) {
    var live = document.createElement('span');
    live.className = 'aq-live off'; live.id = 'aqLiveDot';
    live.title = 'Live data sync';
    live.innerHTML = '<i></i><span>Live</span>';
    var actions = header.querySelector('.top-actions, .top-right') || header;
    actions.insertBefore(live, actions.firstChild);
    var setLive = function (status) {
      var on = status === 'SUBSCRIBED';
      live.classList.toggle('off', !on);
      live.querySelector('span').textContent = on ? 'Live' : 'Sync…';
    };
    if (window.__aqLiveStatus) setLive(window.__aqLiveStatus);
    window.addEventListener('aq-live-status', function (e) { setLive(e.detail); });
  }
  document.querySelectorAll('table').forEach(function (t) { t.classList.add('aq-table'); });
  var numRe = /^[\s₹$]*-?[\d,]+(\.\d+)?\s*(%|kg|L|jars?)?\s*$/i;
  var decorateTables = function () {
    document.querySelectorAll('tbody td').forEach(function (td) {
      if (td.dataset.aqDone) return; td.dataset.aqDone = '1';
      var text = (td.textContent || '').trim();
      if (text.length > 90 && !td.title) td.title = text;
      if (numRe.test(text)) td.classList.add('aq-num');
    });
  };
  decorateTables();
  new MutationObserver(function () { decorateTables(); })
    .observe(document.body, { childList: true, subtree: true });

  /* ---------- Bottom navigation ---------- */
  var ICONS = {
    home: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 11l8-7 8 7"/><path d="M6 9.5V20h12V9.5"/><path d="M10 20v-5h4v5"/></svg>',
    orders: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 3h12l2 4v13H4V7l2-4Z"/><path d="M4 7h16M9 11h6M9 15h6"/></svg>',
    plus: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>',
    customers: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="9" cy="8" r="3.5"/><path d="M2.5 20c.5-3.5 2.7-5.2 6.5-5.2s6 1.7 6.5 5.2M16 5.2a3.5 3.5 0 0 1 0 6.8m2 3c2.1.7 3.2 2.3 3.5 5"/></svg>',
    menu: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M4 7h16M4 12h16M4 17h16"/></svg>'
  };
  var TABS = [
    { href: 'Dashboard', icon: 'home', label: 'Home' },
    { href: 'Orders', icon: 'orders', label: 'Orders' },
    { href: 'POS', icon: 'plus', label: 'POS', fab: true },
    { href: 'Customers', icon: 'customers', label: 'Customers' }
  ];
  var nav = document.createElement('nav');
  nav.id = 'aqBottomNav';
  nav.setAttribute('aria-label', 'Primary');
  var tabPages = TABS.map(function (t) { return t.href.toLowerCase(); });
  nav.innerHTML = TABS.map(function (t) {
    var active = page === t.href.toLowerCase();
    return '<a class="aq-tab' + (t.fab ? ' aq-tab-fab' : '') + (active ? ' active' : '') +
      '" href="' + t.href + '"' + (active ? ' aria-current="page"' : '') + '>' +
      (t.fab ? '<span class="aq-fab">' + ICONS[t.icon] + '</span>' : ICONS[t.icon]) +
      '<span>' + t.label + '</span></a>';
  }).join('') +
    '<button type="button" class="aq-tab' + (tabPages.indexOf(page) === -1 ? ' active' : '') +
    '" data-aq-more aria-label="Open menu" aria-expanded="false">' + ICONS.menu +
    '<span>More</span></button>';
  body.appendChild(nav);

  /* ---------- Drawer toggle (existing sidebar + overlay) ---------- */
  var sidebar = document.querySelector('.sidebar');
  var overlay = document.getElementById('mobileOverlay') ||
    document.getElementById('overlay') ||
    document.getElementById('ffMenuShade') ||
    document.querySelector('.mobile-overlay, .ff-menu-shade, .overlay');
  /* Each page's own open class: Coupons/Accounts/Reports/Settings use
     "open", the rest use "mobile-open" (their overlay handlers match). */
  var openClass = (document.getElementById('ffMenuToggle') || document.getElementById('menu'))
    ? 'open' : 'mobile-open';
  var moreBtn = nav.querySelector('[data-aq-more]');

  function setDrawer(open) {
    if (!sidebar) return;
    sidebar.classList.toggle(openClass, open);
    if (open) sidebar.classList.remove('collapsed');
    if (overlay) overlay.classList.toggle('show', open);
    if (moreBtn) moreBtn.setAttribute('aria-expanded', open ? 'true' : 'false');
  }
  function drawerOpen() {
    return !!sidebar && (sidebar.classList.contains('mobile-open') || sidebar.classList.contains('open'));
  }

  nav.addEventListener('click', function (e) {
    if (navigator.vibrate) { try { navigator.vibrate(8); } catch (err) {} }
    if (e.target.closest('[data-aq-more]')) {
      setDrawer(!drawerOpen());
      return;
    }
    var tab = e.target.closest('a.aq-tab');
    if (tab) {
      /* Instant active state — no waiting for the next page. */
      nav.querySelectorAll('.aq-tab').forEach(function (el) { el.classList.remove('active'); });
      tab.classList.add('active');
    }
  });
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape' && drawerOpen()) setDrawer(false);
  });
  var resizeTimer = null;
  window.addEventListener('resize', function () {
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () {
      if (window.innerWidth > 900 && drawerOpen()) setDrawer(false);
    }, 150);
  }, { passive: true });

  /* ---------- Idle-prefetch bottom-nav targets ---------- */
  var conn = navigator.connection;
  if (!conn || (!conn.saveData && !/2g/.test(conn.effectiveType || ''))) {
    var idle = window.requestIdleCallback || function (fn) { return setTimeout(fn, 1200); };
    idle(function () {
      TABS.forEach(function (t) { prefetch(t.href); });
    }, { timeout: 3000 });
  }
})();
