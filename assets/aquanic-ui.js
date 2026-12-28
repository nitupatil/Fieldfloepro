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

  var header = document.querySelector('header.topbar, header.top');
  /* No app-bar title, no Live pill (user: table starts at top). */
  /* ---------- Icon rail sidebar (desktop): logo + icons only.
     Hover shows the name as a tooltip only — the menu does NOT open.
     Expand/collapse only via the pin button, preference remembered.
     Mobile drawer/bottom nav unchanged. ---------- */
  var railSidebar = document.querySelector('.sidebar');
  if (railSidebar) {
    body.classList.add('aq-erp-v18');
    var applyRail = function () {
      var saved = null;
      try { saved = localStorage.getItem('aqSidebarCollapsed'); } catch (e) {}
      var collapsed = saved !== null ? saved === '1' : window.innerWidth < 1200;
      body.classList.toggle('aq-side-collapsed', collapsed);
      railSidebar.classList.toggle('collapsed', collapsed);
      var main = document.querySelector('.main, .main-wrap');
      if (main) main.classList.toggle('expanded', collapsed);
    };
    applyRail();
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
  /* Summary hidden by default; no header Summary button. */
  body.classList.add('aq-hide-summary');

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

  /* Force-hide chrome inline (beats any page CSS / stale cache):
     header, hamburger (all variants), expand control, Live pill. */
  document.querySelectorAll('header.topbar, header.top,' +
    ' [class*="aq-live"], #aqLiveDot, .aq-summary-toggle, .aq-app-title, .heading')
    .forEach(function (el) {
      el.style.setProperty('display', 'none', 'important');
    });
  var rail = document.querySelector('.sidebar'); /* menu drawer transform owned by aquanic-menu.css */

  /* ---------- Desktop ERP top header: breadcrumb/search/quick/profile ---------- */
  var mainEl = document.querySelector('.main, .main-wrap');
  if (mainEl && rail) {
    var modules = [];
    rail.querySelectorAll('.nav-link').forEach(function (a) {
      var label = a.querySelector('.nav-text');
      modules.push({ name: (label ? label.textContent : a.textContent).trim(), href: a.getAttribute('href') });
    });
    var pageTitle = TITLES[page] || 'Aquanic';
    var topbar = document.createElement('div');
    topbar.className = 'aq-erp-topbar';
    topbar.innerHTML = '<button type="button" class="aq-collapse-btn" aria-label="Collapse or expand menu">☰</button>' +
      '<nav class="aq-erp-crumb" aria-label="Breadcrumb"><span>Workspace</span><span>/</span><strong></strong></nav>' +
      '<div class="aq-erp-search"><span aria-hidden="true">⌕</span><input type="search" placeholder="Search modules…  ( / )" aria-label="Search modules"><div class="aq-erp-results" role="listbox"></div></div>' +
      '<div class="aq-erp-quick"><a href="POS">+ New order</a><a class="alt" href="Customers">Customers</a></div>' +
      '<a class="aq-erp-iconbtn" href="WhatsApp" title="Notifications / WhatsApp" aria-label="Notifications">🔔</a>' +
      '<button type="button" class="aq-erp-iconbtn aq-erp-refresh" title="Refresh" aria-label="Refresh">↻</button>' +
      '<a class="aq-erp-avatar" href="Settings" title="Profile & settings" aria-label="Profile and settings">A</a><span class="aq-erp-admin-name" id="topAdminName">Administrator</span>';
    topbar.querySelector('.aq-erp-crumb strong').textContent = pageTitle;
    var userNameEl = document.getElementById('userName');
    var syncAdminName = function () {
      var nm = userNameEl && userNameEl.textContent.trim() ? userNameEl.textContent.trim() : 'Administrator';
      topbar.querySelector('.aq-erp-avatar').textContent = nm.charAt(0).toUpperCase();
      var nameEl = topbar.querySelector('.aq-erp-admin-name');
      if (nameEl) nameEl.textContent = nm;
    };
    syncAdminName();
    if (userNameEl) new MutationObserver(syncAdminName).observe(userNameEl, { childList: true, characterData: true, subtree: true });
    mainEl.insertBefore(topbar, mainEl.firstChild);
    topbar.querySelector('.aq-collapse-btn').addEventListener('click', function () {
      /* Menu stays exact same full size everywhere; clear any old collapsed state. */
      body.classList.remove('aq-side-collapsed');
      document.documentElement.classList.remove('aq-side-collapsed', 'aq-menu-collapsed');
      rail.classList.remove('collapsed');
      try { localStorage.setItem('aqSidebarCollapsed', '0'); } catch (e) {}
    });
    topbar.querySelector('.aq-erp-refresh').addEventListener('click', function () { location.reload(); });
    var searchInput = topbar.querySelector('.aq-erp-search input');
    var results = topbar.querySelector('.aq-erp-results');
    var renderResults = function () {
      var q = searchInput.value.trim().toLowerCase();
      var hits = modules.filter(function (m) { return !q || m.name.toLowerCase().indexOf(q) !== -1; });
      results.innerHTML = hits.map(function (m) { return '<a role="option" href="' + m.href + '">' + m.name + '</a>'; }).join('') ||
        '<a role="option" aria-disabled="true">No module found</a>';
      results.classList.add('open');
    };
    searchInput.addEventListener('focus', renderResults);
    searchInput.addEventListener('input', renderResults);
    searchInput.addEventListener('keydown', function (e) {
      if (e.key === 'Enter') { var first = results.querySelector('a[href]'); if (first) location.href = first.getAttribute('href'); }
      if (e.key === 'Escape') results.classList.remove('open');
    });
    document.addEventListener('click', function (e) { if (!topbar.contains(e.target)) results.classList.remove('open'); });
    document.addEventListener('keydown', function (e) {
      if (e.key === '/' && !/INPUT|TEXTAREA|SELECT/.test(document.activeElement.tagName)) { e.preventDefault(); searchInput.focus(); }
    });
  }


  /* ---------- Constant colorful menu icons (same on every tab) ---------- */
  var AQ_ICONS = {
    dashboard:['linear-gradient(135deg,#f59e0b,#f97316)','<path d="M4 11l8-7 8 7v9a1 1 0 0 1-1 1h-5v-6h-4v6H5a1 1 0 0 1-1-1Z"/>'],
    orders:['linear-gradient(135deg,#2563eb,#06b6d4)','<path d="M6 2h9l5 5v13a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2Zm8 1.5V8h4.5ZM8 12h8v2H8Zm0 4h8v2H8Z"/>'],
    pos:['linear-gradient(135deg,#16a34a,#84cc16)','<path d="M11 5h2v6h6v2h-6v6h-2v-6H5v-2h6Z"/><circle cx="12" cy="12" r="10" fill="none" stroke="#fff" stroke-width="2"/>'],
    customers:['linear-gradient(135deg,#db2777,#f472b6)','<circle cx="9" cy="8" r="4"/><path d="M2 21c.6-4 3.4-6 7-6s6.4 2 7 6ZM17 4.6a4 4 0 0 1 0 7.2c2.7.7 4.4 2.8 5 6.2h-3.2c-.5-2.6-1.7-4.3-3.8-5.1Z"/>'],
    map:['linear-gradient(135deg,#0891b2,#22d3ee)','<path d="M12 2a7 7 0 0 1 7 7c0 5.2-7 13-7 13S5 14.2 5 9a7 7 0 0 1 7-7Zm0 9.5A2.5 2.5 0 1 0 12 6a2.5 2.5 0 0 0 0 5.5Z"/>'],
    inventory:['linear-gradient(135deg,#0284c7,#38bdf8)','<path d="M12 2s6 6.6 6 11a6 6 0 1 1-12 0c0-4.4 6-11 6-11Zm0 15.5A3.5 3.5 0 0 0 15.5 14c0-1-.5-2.2-1.2-3.4-.6 1-1.4 1.6-2.3 1.9Z"/>'],
    accounts:['linear-gradient(135deg,#059669,#34d399)','<path d="M5 3h14a1 1 0 0 1 1 1v16a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1Zm3 4v2h8V7Zm1.2 4.2h5.6l-2 2.3h2v1.7h-2.3l2.3 2.8h-2.2l-2.3-2.9V18H9v-2.9l-2.3 2.9H4.5l2.3-2.8H4.5v-1.7h2l-2-2.3Z" transform="translate(1.5 0) scale(.92)"/>'],
    reorder:['linear-gradient(135deg,#7c3aed,#a78bfa)','<path d="M12 5V1L6 6l6 5V7a5 5 0 1 1-5 5H5a7 7 0 1 0 7-7Z"/>'],
    whatsapp:['linear-gradient(135deg,#128c4a,#25d366)','<path d="M12 2a10 10 0 0 0-8.6 15.1L2 22l5-1.3A10 10 0 1 0 12 2Zm5.2 14.2c-.2.6-1.3 1.2-1.8 1.2-.5.1-1 .2-3.4-.7-2.9-1.2-4.7-4.1-4.9-4.3-.1-.2-1.1-1.5-1.1-2.9s.7-2 1-2.3c.2-.3.5-.3.7-.3h.5c.2 0 .4 0 .6.5l.9 2.1c.1.2.1.4 0 .6l-.4.6-.4.5c-.1.1-.3.3-.1.6.2.3.8 1.4 1.8 2.2 1.2 1.1 2.3 1.5 2.6 1.6.3.1.5.1.7-.1l1-1.2c.2-.3.4-.2.7-.1l2.1 1c.3.2.5.3.6.4 0 .1 0 .7-.2 1.3Z"/>'],
    calendar:['linear-gradient(135deg,#dc2626,#fb7185)','<path d="M5 3h2V1h2v2h6V1h2v2h2a2 2 0 0 1 2 2v15a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2Zm0 6v11h14V9Z"/>'],
    employeesetup:['linear-gradient(135deg,#ea580c,#fbbf24)','<circle cx="10" cy="8" r="4"/><path d="M3 21c.6-4 3.4-6 7-6 1.5 0 2.8.3 3.9 1L12 18l2 2 7-7-2-2-2.5 2.5A9.6 9.6 0 0 0 10 13c-3.6 0-6.4 2-7 6Z"/>'],
    coupons:['linear-gradient(135deg,#c026d3,#e879f9)','<path d="M3 8a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v2a3 3 0 0 0 0 6v1a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-1a3 3 0 0 0 0-6Zm10-1v2h2V7Zm0 4v2h2v-2Zm0 4v2h2v-2Z"/>'],
    reports:['linear-gradient(135deg,#4f46e5,#818cf8)','<path d="M4 20V10h3v10Zm6.5 0V4h3v16ZM17 20v-7h3v7Z"/>'],
    settings:['linear-gradient(135deg,#475569,#94a3b8)','<path d="M19.4 13a7.5 7.5 0 0 0 0-2l2-1.6-2-3.4-2.4 1a7.6 7.6 0 0 0-1.7-1L14.9 3H9.1l-.4 3a7.6 7.6 0 0 0-1.7 1l-2.4-1-2 3.4L4.6 11a7.5 7.5 0 0 0 0 2l-2 1.6 2 3.4 2.4-1a7.6 7.6 0 0 0 1.7 1l.4 3h5.8l.4-3a7.6 7.6 0 0 0 1.7-1l2.4 1 2-3.4ZM12 15.5A3.5 3.5 0 1 1 12 8.5a3.5 3.5 0 0 1 0 7Z"/>'],
    delivery:['linear-gradient(135deg,#0d9488,#2dd4bf)','<path d="M3 6h11v10H3Zm11 3h4l3 3v4h-7ZM7 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Zm10 0a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z"/>']
  };
  document.querySelectorAll('.sidebar .nav-link').forEach(function (a) {
    var key = (a.dataset.page || (a.getAttribute('href') || '').split('/').pop() || '')
      .replace(/\.html$/i, '').toLowerCase();
    var def = AQ_ICONS[key]; if (!def) return;
    var label = a.querySelector('.nav-text') || a.querySelector('span');
    var name = (label && label.textContent.trim()) || a.textContent.trim();
    if (a.querySelector('.aq-nav-ico')) { /* baked into HTML: first paint, leave as-is */
      a.dataset.aqTip = name; a.setAttribute('aria-label', name); return;
    }
    a.innerHTML = '<i class="aq-nav-ico" style="display:grid!important;visibility:visible!important;opacity:1!important;background:' + def[0] + '">' +
      '<svg viewBox="0 0 24 24" fill="#fff" aria-hidden="true" style="display:block!important;visibility:visible!important;opacity:1!important">' + def[1] + '</svg></i>' +
      '<span class="nav-text">' + name + '</span>';
    a.dataset.aqTip = name; a.setAttribute('aria-label', name);
  });

  /* ---------- Recent activity: popup on click, not on the page ---------- */
  var recentSection = null;
  document.querySelectorAll('h2, h3').forEach(function (h) {
    if (recentSection || !/^\s*recent\b/i.test(h.textContent || '')) return;
    recentSection = h.closest('section, .card, .panel') || h.parentElement;
  });
  if (recentSection && recentSection.parentElement) {
    var recentOverlay = document.createElement('div');
    recentOverlay.className = 'aq-recent-overlay'; recentOverlay.setAttribute('role', 'dialog');
    recentOverlay.style.cssText = 'position:fixed;inset:0;z-index:9999;display:none;align-items:center;justify-content:center;padding:16px;background:rgba(11,18,32,.55)';
    recentOverlay.setAttribute('aria-modal', 'true'); recentOverlay.setAttribute('aria-label', 'Recent activity');
    recentOverlay.innerHTML = '<div class="aq-recent-box"><div class="aq-recent-head">' +
      '<strong>Recent activity</strong><button type="button" class="aq-recent-close" aria-label="Close">×</button></div></div>';
    recentOverlay.querySelector('.aq-recent-box').appendChild(recentSection);
    document.body.appendChild(recentOverlay);
    var recentBtn = document.createElement('button');
    recentBtn.type = 'button'; recentBtn.className = 'aq-float-recent';
    recentBtn.textContent = '🕘 Recent';
    recentBtn.style.cssText = 'position:relative;z-index:10000;pointer-events:auto;cursor:pointer';
    var openRecent = function (e) { if (e) { e.preventDefault(); e.stopPropagation(); }
      recentOverlay.classList.add('open'); recentOverlay.style.display = 'flex'; };
    recentBtn.addEventListener('click', openRecent);
    recentBtn.onclick = openRecent;
    floatWrap.insertBefore(recentBtn, floatWrap.firstChild);
    var closeRecent = function () { recentOverlay.classList.remove('open'); recentOverlay.style.display = 'none'; };
    recentOverlay.querySelector('.aq-recent-close').addEventListener('click', closeRecent);
    recentOverlay.addEventListener('click', function (e) { if (e.target === recentOverlay) closeRecent(); });
    document.addEventListener('keydown', function (e) { if (e.key === 'Escape') closeRecent(); });
  }

  /* ---------- Bottom navigation ---------- */
  var ICONS = {
    home: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 11l8-7 8 7"/><path d="M6 9.5V20h12V9.5"/><path d="M10 20v-5h4v5"/></svg>',
    orders: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 3h12l2 4v13H4V7l2-4Z"/><path d="M4 7h16M9 11h6M9 15h6"/></svg>',
    pos: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 4h2l2.5 12h10L20 8H6M9 20h.01M17 20h.01"/></svg>',
    plus: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>',
    customers: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="9" cy="8" r="3.5"/><path d="M2.5 20c.5-3.5 2.7-5.2 6.5-5.2s6 1.7 6.5 5.2M16 5.2a3.5 3.5 0 0 1 0 6.8m2 3c2.1.7 3.2 2.3 3.5 5"/></svg>',
    menu: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M4 7h16M4 12h16M4 17h16"/></svg>'
  };
  var TABS = [
    { href: 'Dashboard', icon: 'home', label: 'Overview' },
    { href: 'Orders', icon: 'orders', label: 'Orders' },
    { href: 'POS', icon: 'pos', label: 'POS' },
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
      (t.fab ? '<span class="aq-fab">' + ICONS[t.icon] + '</span>' : '<span class="aq-tab-ico">' + ICONS[t.icon] + '</span>') +
      '<span>' + t.label + '</span></a>';
  }).join('');
  body.appendChild(nav);


  /* Mobile app: app bar, More tab, table-card labels */
  var more = document.createElement('button');
  more.type='button'; more.className='aq-tab'; more.dataset.aqMore='1'; more.setAttribute('aria-expanded','false');
  more.innerHTML = '<span class="aq-tab-ico">' + ICONS.menu + '</span><span>More</span>'; nav.appendChild(more);
  var title = (document.querySelector('h1')||{}).textContent || document.title.replace(/\s*[-|].*$/,'') || 'Aquanic';
  var bar=document.createElement('div'); bar.className='aq-appbar';
  bar.innerHTML='<img src="assets/aquanic-logo.svg" alt="Aquanic" onerror="this.style.display=\'none\'"><div><strong>Aquanic</strong><small></small></div><button type="button" aria-label="Refresh">↻</button>';
  bar.querySelector('small').textContent=title.trim();
  bar.querySelector('button').addEventListener('click',function(){location.reload();});
  document.body.insertBefore(bar, document.body.firstChild);
  /* Blinkit-style search pill: mirrors the page's own search box */
  var pageSearch = document.querySelector('input[type="search"], input[placeholder*="earch" i]');
  if (pageSearch) {
    var pill = document.createElement('label'); pill.className = 'aq-mobile-search';
    pill.innerHTML = '<span aria-hidden="true">⌕</span>';
    var pillInput = document.createElement('input');
    pillInput.type = 'search'; pillInput.placeholder = pageSearch.placeholder || 'Search…';
    pillInput.setAttribute('aria-label', 'Search');
    pill.appendChild(pillInput); bar.appendChild(pill);
    pillInput.addEventListener('input', function () {
      pageSearch.value = pillInput.value;
      pageSearch.dispatchEvent(new Event('input', { bubbles: true }));
      pageSearch.dispatchEvent(new Event('keyup', { bubbles: true }));
    });
    pageSearch.addEventListener('input', function () { if (pillInput.value !== pageSearch.value) pillInput.value = pageSearch.value; });
  }
  function labelCards(){
    document.querySelectorAll('table').forEach(function(t){
      var heads=[].map.call(t.querySelectorAll('thead th'),function(th){return th.textContent.trim();});
      t.querySelectorAll('tbody tr').forEach(function(tr){
        [].forEach.call(tr.children,function(td,i){ if(heads[i]) td.dataset.label=heads[i]; });
      });
    });
  }
  labelCards(); new MutationObserver(labelCards).observe(document.body,{childList:true,subtree:true});

  /* ---------- Drawer toggle (existing sidebar + overlay) ---------- */
  var sidebar = document.querySelector('.sidebar');
  var drawerOverlay = document.getElementById('mobileOverlay') ||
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
    if(open)sidebar.classList.remove('collapsed');else if(window.innerWidth<768)sidebar.classList.add('collapsed');
    if (drawerOverlay) drawerOverlay.classList.toggle('show', open);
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
