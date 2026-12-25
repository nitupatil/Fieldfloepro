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
    live.innerHTML = '<i></i>';
    var actions = header.querySelector('.top-actions, .top-right') || header;
    actions.insertBefore(live, actions.firstChild);
    var setLive = function (status) {
      var on = status === 'SUBSCRIBED';
      live.classList.toggle('off', !on);
      live.title = on ? 'Live data sync' : 'Syncing';
    };
    if (window.__aqLiveStatus) setLive(window.__aqLiveStatus);
    window.addEventListener('aq-live-status', function (e) { setLive(e.detail); });
  }
  /* ---------- Icon rail sidebar (desktop): logo + icons only.
     Hover shows the name as a tooltip only — the menu does NOT open.
     Expand/collapse only via the pin button, preference remembered.
     Mobile drawer/bottom nav unchanged. ---------- */
  var railSidebar = document.querySelector('.sidebar');
  if (railSidebar) {
    var applyRail = function () {
      railSidebar.classList.add('collapsed');
      var main = document.querySelector('.main, .main-wrap');
      if (main) main.classList.add('expanded');
    };
    applyRail(); /* fixed icon rail: never expands/shrinks */
    railSidebar.querySelectorAll('.nav-link').forEach(function (a) {
      var label = a.querySelector('.nav-text') || a.querySelector('span');
      var name = (label && label.textContent.trim()) || a.textContent.trim();
      if (name) {
        a.dataset.aqTip = name;
        a.removeAttribute('title');
        a.setAttribute('aria-label', name);
      }
    });
    var brand = railSidebar.querySelector('.aq-brand');
    if (brand) { brand.dataset.aqTip = 'Aquanic'; brand.removeAttribute('title'); }
    /* Name tooltip on hover/focus while collapsed (fixed-position so the
       rail's overflow cannot clip it); never expands the menu. */
    var railTip = document.createElement('div');
    railTip.className = 'aq-rail-tip';
    railTip.setAttribute('role', 'tooltip');
    document.body.appendChild(railTip);
    var hideRailTip = function () { railTip.classList.remove('show'); };
    var showRailTip = function (el) {
      if (!railSidebar.classList.contains('collapsed')) return;
      var name = el.dataset && el.dataset.aqTip;
      if (!name) return;
      var r = el.getBoundingClientRect();
      railTip.textContent = name;
      railTip.style.left = (r.right + 10) + 'px';
      railTip.style.top = (r.top + r.height / 2) + 'px';
      railTip.classList.add('show');
    };
    railSidebar.addEventListener('mouseover', function (e) {
      var el = e.target.closest && e.target.closest('[data-aq-tip]');
      if (el) showRailTip(el); else hideRailTip();
    });
    railSidebar.addEventListener('mouseleave', hideRailTip);
    railSidebar.addEventListener('focusin', function (e) {
      var el = e.target.closest && e.target.closest('[data-aq-tip]');
      if (el) showRailTip(el);
    });
    railSidebar.addEventListener('focusout', hideRailTip);
    railSidebar.addEventListener('click', hideRailTip);
    window.addEventListener('scroll', hideRailTip, true);
  }

  /* ---------- Excel-style tables: column filter row under headings ---------- */
  document.querySelectorAll('table').forEach(function (t) { t.classList.add('aq-table'); });
  var numRe = /^[\s₹$]*-?[\d,]+(\.\d+)?\s*(%|kg|L|jars?)?\s*$/i;
  var updateShowingCount = function (table, visible, rendered) {
    var scope = table.closest('section, .panel, .card, main, .main, .main-wrap') || document;
    var el = scope.querySelector('#ordersShowing, [data-aq-showing], .aq-showing, [id$="Showing"]') ||
      document.getElementById('ordersShowing');
    if (!el) return;
    var text = el.textContent || '';
    var totalMatch = text.match(/\bof\s+([\d,]+)/i);
    var total = totalMatch ? totalMatch[1] : String(rendered);
    var nounMatch = text.match(/\bof\s+[\d,]+\s+([A-Za-z]+)/i);
    var noun = nounMatch ? nounMatch[1] : 'rows';
    el.textContent = 'Showing ' + visible + ' of ' + total + ' ' + noun;
  };
  var AQ_BLANK = '__aq_blank__';
  var cellValue = function (cell) {
    return cell ? (cell.textContent || '').replace(/\s+/g, ' ').trim() : '';
  };
  var applyColFilters = function (table) {
    var inputs = table.querySelectorAll('.aq-col-filter');
    var values = Array.prototype.map.call(inputs, function (i) {
      return i.value || '';
    });
    var visible = 0, rendered = 0;
    table.querySelectorAll('tbody tr').forEach(function (tr) {
      var cells = tr.children;
      if (cells.length === 1 && cells[0].colSpan > 1) return; /* loading/empty */
      rendered++;
      var show = values.every(function (v, idx) {
        if (!v) return true;
        var text = cellValue(cells[idx]);
        return v === AQ_BLANK ? text === '' : text === v;
      });
      tr.style.display = show ? '' : 'none';
      if (show) visible++;
    });
    updateShowingCount(table, visible, rendered);
  };
  /* Dropdown options: All + unique values from rendered rows, sorted.
     Rebuilt after live re-renders, preserving the current selection. */
  var populateColFilters = function (table) {
    var selects = table.querySelectorAll('select.aq-col-filter');
    if (!selects.length) return;
    var rows = Array.prototype.filter.call(
      table.querySelectorAll('tbody tr'), function (tr) {
        return !(tr.children.length === 1 && tr.children[0].colSpan > 1);
      });
    selects.forEach(function (sel) {
      var idx = Number(sel.dataset.aqCol || 0);
      var seen = {}, values = [], hasBlank = false;
      rows.forEach(function (tr) {
        var text = cellValue(tr.children[idx]);
        if (!text) { hasBlank = true; return; }
        if (!seen[text]) { seen[text] = 1; values.push(text); }
      });
      values.sort(function (a, b) {
        return a.localeCompare(b, undefined, { numeric: true, sensitivity: 'base' });
      });
      if (values.length > 100) values = values.slice(0, 100);
      var sig = (hasBlank ? '1' : '0') + '|' + values.join('\u0001');
      if (sel.dataset.aqSig === sig) return;
      sel.dataset.aqSig = sig;
      var current = sel.value;
      sel.innerHTML = '';
      var all = document.createElement('option');
      all.value = ''; all.textContent = 'All';
      sel.appendChild(all);
      if (hasBlank) {
        var blank = document.createElement('option');
        blank.value = AQ_BLANK; blank.textContent = '(Blank)';
        sel.appendChild(blank);
      }
      values.forEach(function (v) {
        var opt = document.createElement('option');
        opt.value = v;
        opt.textContent = v.length > 60 ? v.slice(0, 57) + '…' : v;
        opt.title = v;
        sel.appendChild(opt);
      });
      sel.value = current;
      if (sel.value !== current) sel.value = '';
    });
  };
  var clearColFilters = function (table) {
    table.querySelectorAll('.aq-col-filter').forEach(function (i) { i.value = ''; });
    applyColFilters(table);
  };
  /* Page-level Clear filters buttons must also clear column filters.
     Document bubble runs after the page's own handler re-renders. */
  document.addEventListener('click', function (e) {
    var btn = e.target.closest && e.target.closest(
      '#clearFilters, [data-clear-filters], .clear-filters');
    if (!btn || btn.classList.contains('aq-filter-clear')) return;
    document.querySelectorAll('table[data-aq-filter-row]').forEach(clearColFilters);
  });
  var addFilterRow = function (table) {
    if (table.dataset.aqFilterRow) return;
    if (table.closest('.statement-card, .bill-sheet')) return;
    var thead = table.querySelector('thead');
    if (!thead) return;
    var headRow = thead.querySelector('tr');
    if (!headRow || headRow.children.length < 2) return;
    table.dataset.aqFilterRow = '1';
    if (headRow.offsetHeight) table.style.setProperty('--aq-head-h', headRow.offsetHeight + 'px');
    var row = document.createElement('tr');
    row.className = 'aq-filter-row';
    Array.prototype.forEach.call(headRow.children, function (th, idx) {
      var cell = document.createElement('th');
      var heading = (th.textContent || '').trim();
      if (/^(actions?|action|edit|view|)$/i.test(heading)) {
        var clear = document.createElement('button');
        clear.type = 'button';
        clear.className = 'aq-filter-clear';
        clear.textContent = 'Clear';
        clear.title = 'Clear column filters';
        clear.addEventListener('click', function () { clearColFilters(table); });
        cell.appendChild(clear);
      } else {
        var select = document.createElement('select');
        select.className = 'aq-col-filter';
        select.dataset.aqCol = String(idx);
        select.setAttribute('aria-label', 'Filter by ' + heading);
        var all = document.createElement('option');
        all.value = ''; all.textContent = 'All';
        select.appendChild(all);
        select.addEventListener('change', function () { applyColFilters(table); });
        cell.appendChild(select);
      }
      row.appendChild(cell);
    });
    thead.appendChild(row);
  };
  var decorateTables = function () {
    document.querySelectorAll('table').forEach(function (t) {
      t.classList.add('aq-table');
      addFilterRow(t);
      var headRow = t.querySelector('thead tr:not(.aq-filter-row)');
      if (headRow && headRow.offsetHeight)
        t.style.setProperty('--aq-head-h', headRow.offsetHeight + 'px');
    });
    /* Summary chips: label + value only; long detail moves to tooltip */
    document.querySelectorAll('.kpis>.kpi, .stats>.stat, .order-kpis>.order-kpi, ' +
      '.top-stats>.top-stat, #summaryCards>.card').forEach(function (chip) {
      var detail = chip.querySelector('.kpi-foot');
      var text = detail ? (detail.textContent || '').trim() : '';
      if (text && chip.title !== text) chip.title = text;
    });
    document.querySelectorAll('tbody td:not([data-aq-done])').forEach(function (td) {
      td.dataset.aqDone = '1';
      var text = (td.textContent || '').trim();
      if (text.length > 90 && !td.title) td.title = text;
      if (numRe.test(text)) td.classList.add('aq-num');
    });
    document.querySelectorAll('tbody tr:not([data-aq-row-done])').forEach(function (tr) {
      tr.dataset.aqRowDone = '1';
      var text = (tr.textContent || '').toLowerCase();
      if (/cancelled|canceled/.test(text)) tr.classList.add('aq-row-cancelled');
      else if (/balance due|amount due|unpaid/.test(text)) tr.classList.add('aq-row-due');
      else if (/\bpaid\b|delivered/.test(text)) tr.classList.add('aq-row-paid');
    });
    /* Repopulate dropdown values + re-apply after live-sync re-renders.
       Skip the O(rows x cols) rebuild when the row count is unchanged,
       so big tables stay smooth on every live-sync tick. */
    document.querySelectorAll('table[data-aq-filter-row]').forEach(function (t) {
      var rowCount = t.querySelectorAll('tbody tr').length;
      if (t.dataset.aqRowCount !== String(rowCount)) {
        t.dataset.aqRowCount = String(rowCount);
        populateColFilters(t);
      }
      if (Array.prototype.some.call(t.querySelectorAll('.aq-col-filter'),
            function (i) { return i.value; })) applyColFilters(t);
    });
  };
  decorateTables();
  var decorateTimer = null;
  new MutationObserver(function () {
    clearTimeout(decorateTimer);
    decorateTimer = setTimeout(decorateTables, 200);
  }).observe(document.body, { childList: true, subtree: true });

  /* ---------- Sheet behaviour: row selection + summary toggle ---------- */
  document.addEventListener('click', function (e) {
    if (e.target.closest('a, button, input, select, textarea, label')) return;
    var tr = e.target.closest && e.target.closest('tbody tr');
    if (!tr) return;
    var table = tr.closest('table');
    if (!table) return;
    table.querySelectorAll('tr.aq-selected').forEach(function (r) {
      r.classList.remove('aq-selected');
    });
    tr.classList.add('aq-selected');
  });
  if (header && document.querySelector(
      '.kpis, .stats, .order-kpis, .top-stats, .summary-grid, #summaryCards')) {
    var sumToggle = document.createElement('button');
    sumToggle.type = 'button';
    sumToggle.className = 'aq-summary-toggle';
    sumToggle.textContent = 'Summary';
    sumToggle.title = 'Show or hide the summary strip';
    var savedSummary = null;
    try { savedSummary = localStorage.getItem('aqSummary'); } catch (e) {}
    if (savedSummary !== 'shown') body.classList.add('aq-hide-summary');
    sumToggle.setAttribute('aria-pressed',
      body.classList.contains('aq-hide-summary') ? 'false' : 'true');
    sumToggle.addEventListener('click', function () {
      var hidden = body.classList.toggle('aq-hide-summary');
      sumToggle.setAttribute('aria-pressed', hidden ? 'false' : 'true');
      try { localStorage.setItem('aqSummary', hidden ? 'hidden' : 'shown'); } catch (e) {}
    });
    var headerActions = header.querySelector('.top-actions, .top-right') || header;
    headerActions.appendChild(sumToggle);
  }

  /* ---------- Floating Add (+) and Refresh (icon only) ---------- */
  var floatWrap = document.createElement('div');
  floatWrap.className = 'aq-float-actions';
  document.body.appendChild(floatWrap);
  var seenFloat = {};
  document.querySelectorAll('header button, header a, .tools button, .toolbar button, .orders-toolbar button').forEach(function (el) {
    var txt = (el.textContent || '').trim();
    var kind = /refresh/i.test(txt) || el.id === 'refreshBtn' || el.id === 'refresh' ? 'refresh'
      : (/^(＋|\+)?\s*(add|new)\b/i.test(txt) && el.closest('header')) ? 'add' : null;
    if (!kind || seenFloat[kind]) return;
    seenFloat[kind] = true;
    el.classList.add(kind === 'add' ? 'aq-float-add' : 'aq-float-refresh');
    el.setAttribute('aria-label', kind === 'add' ? txt : 'Refresh');
    el.title = kind === 'add' ? txt : 'Refresh';
    el.textContent = kind === 'add' ? '+' : '↻';
    floatWrap.appendChild(el);
  });
  if (!seenFloat.refresh) {
    var rb = document.createElement('button');
    rb.type = 'button'; rb.className = 'aq-float-refresh';
    rb.textContent = '↻'; rb.title = 'Refresh'; rb.setAttribute('aria-label', 'Refresh');
    rb.addEventListener('click', function () { location.reload(); });
    floatWrap.appendChild(rb);
  }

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
  }).join('');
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
    sidebar.classList.add('collapsed');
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
