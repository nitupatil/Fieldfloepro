import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const css = readFileSync(new URL('../assets/aquanic-ui.css', import.meta.url), 'utf8');
const orders = readFileSync(new URL('../Orders.html', import.meta.url), 'utf8');

test('sidebar width, main margin and topbar left all align at 232px', () => {
  assert.match(css, /\.sidebar\{width:232px!important;min-width:232px!important/);
  assert.match(css, /\.main,body\.aq-shell \.main-wrap\{margin-left:232px!important/);
  assert.match(css, /header\.topbar,body\.aq-shell header\.top\{left:232px!important/);
  assert.match(css, /box-sizing:border-box/);
});
test('KPI cards compact, no stretch empty space', () => {
  assert.match(css, /\.kpis,body\.aq-shell \.stats\{align-items:start\}/);
  assert.match(css, /\.kpi-value\{font-size:23px!important;margin:6px 0 3px!important/);
});
test('orders table fits 1366: fixed layout, no 1380 min-width, clamped address', () => {
  assert.match(css, /\.orders-table\{min-width:0!important;width:100%;table-layout:fixed/);
  assert.match(css, /-webkit-line-clamp:3/);
  assert.match(css, /\[hidden\]\{display:none!important\}/);
  assert.match(orders, /sm\.hidden=filtered\.length>=allFiltered\.length/);
});
test('address popup sticky footer with scroll padding', () => {
  assert.match(css, /\.addr-foot[^{]*\{[^}]*position:sticky;bottom:0/);
  assert.match(css, /scroll-padding-bottom:84px/);
});
test('duplicate floating add hidden on all pages', () => {
  assert.match(css, /body\.aq-shell \.fab,body\.aq-shell \.floating-add\{display:none!important\}/);
});
