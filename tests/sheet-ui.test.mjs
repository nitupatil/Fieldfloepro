import { test } from 'node:test';
import assert from 'node:assert';
import { readFileSync, readdirSync } from 'node:fs';

const css = readFileSync(new URL('../assets/aquanic-ui.css', import.meta.url), 'utf8');
const js = readFileSync(new URL('../assets/aquanic-ui.js', import.meta.url), 'utf8');
const root = new URL('../', import.meta.url);
const pages = readdirSync(root).filter(f => f.endsWith('.html'));

test('sheet grid: dense rows, sticky head/filter, frozen first column', () => {
  assert.match(css, /2026-12-26 SHEET UI/);
  assert.match(css, /tbody td[^{]*\{[^}]*height:28px/);
  assert.match(css, /thead th[^{]*\{[^}]*position:sticky;top:0/);
  assert.match(css, /tr\.aq-filter-row th\{\s*top:30px/);
  assert.match(css, /tbody td:first-child\{\s*position:sticky;left:0/);
  assert.match(css, /tr\.aq-selected/);
});

test('table fills screen: internal scroll, thin header/summary/toolbar', () => {
  assert.match(css, /max-height:calc\(100dvh - 168px\)/);
  assert.match(css, /flex:0 0 42px/);
  assert.match(css, /min-height:26px;gap:0/);
  assert.match(css, /body\.aq-hide-summary/);
  assert.match(js, /aq-summary-toggle/);
  assert.match(js, /aq-selected/);
});

test('large tables stay smooth: decorate only new rows, cached filters', () => {
  assert.match(js, /tbody td:not\(\[data-aq-done\]\)/);
  assert.match(js, /tbody tr:not\(\[data-aq-row-done\]\)/);
  assert.match(js, /aqRowCount/);
});

test('every ERP page loads sheet layer, cache-busted', () => {
  for (const p of pages) {
    const html = readFileSync(new URL(p, root), 'utf8');
    if (html.includes('aquanic-ui.css')) {
      assert.ok(html.includes('aquanic-ui.css?v=20261226-13'), p);
      assert.ok(html.includes('aquanic-ui.js?v=20261226-13'), p);
    }
  }
  for (const p of ['Calendar.html', 'WhatsApp.html']) {
    const html = readFileSync(new URL(p, root), 'utf8');
    assert.ok(html.includes('<body class="aq-shell">'), p);
  }
});

test('live fixes: 36px top-aligned rows, jar column fits, topbar unclipped', () => {
  assert.match(css, /SHEET UI LIVE FIXES/);
  assert.match(css, /height:36px!important;max-height:36px/);
  assert.match(css, /vertical-align:top!important/);
  assert.match(css, /orders-table\{table-layout:fixed;min-width:1080px/);
  assert.match(css, /td:nth-child\(8\)\{width:10%\}/);
  assert.match(css, /header\.topbar[^{]*\{[^}]*overflow:visible!important/);
  assert.match(css, /\.kpis[^{]*\{[^}]*display:flex!important;flex-wrap:nowrap!important/);
  const orders = readFileSync(new URL('Orders.html', root), 'utf8');
  assert.ok(!orders.includes("'<br>Empty received:"), 'jar movement one line');
  assert.match(orders, /aq-cell-row/);
});

test('fixed rail, no hamburger/menu text, floating add/refresh, table at top', () => {
  assert.match(css, /FIXED RAIL \+ FLOATING ACTIONS/);
  assert.match(css, /\.sidebar\{[^}]*width:68px!important/);
  assert.match(css, /\.menu-btn[^{]*\{[^}]*display:none!important|menu-btn,body\.aq-shell #menuBtn/);
  assert.match(css, /\.aq-float-add\{width:56px/);
  assert.match(css, /\.aq-float-refresh\{width:44px/);
  assert.match(js, /aq-float-actions/);
  assert.ok(!js.includes('<span>Live</span>'));
  assert.ok(!js.includes('<span>More</span>'));
});

test('force fix v4: no live pill/hamburger/expand/header, 2-line rows', () => {
  assert.match(css, /FORCE FIX v4/);
  assert.match(css, /\.aq-live,html body\.aq-shell #aqLiveDot/);
  assert.match(css, /\.ff-menu-toggle,html body\.aq-shell #ffMenuToggle/);
  assert.match(css, /tbody tr,html body\.aq-transitions tbody tr\{height:38px!important\}/);
  assert.match(css, /tbody td br\{display:none!important\}/);
  assert.ok(!js.includes("live.className = 'aq-live"), 'no Live pill created');
  assert.ok(!js.includes('sumToggle'), 'no header Summary button');
  assert.match(js, /Force-hide chrome inline/);
  assert.match(js, /setProperty\('display', 'none', 'important'\)/);
  const orders = readFileSync(new URL('Orders.html', root), 'utf8');
  assert.match(orders, /aq-l1/);
  assert.ok(!orders.includes("'<span class=\"muted\">Subtotal '"), 'amount cell 2 lines');
});
