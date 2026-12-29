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
