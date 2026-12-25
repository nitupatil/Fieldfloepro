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
      assert.ok(html.includes('aquanic-ui.css?v=20261226-1'), p);
      assert.ok(html.includes('aquanic-ui.js?v=20261226-1'), p);
    }
  }
  for (const p of ['Calendar.html', 'WhatsApp.html']) {
    const html = readFileSync(new URL(p, root), 'utf8');
    assert.ok(html.includes('<body class="aq-shell">'), p);
  }
});
