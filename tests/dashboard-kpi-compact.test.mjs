import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const css = readFileSync(new URL('../assets/aquanic-ui.css', import.meta.url), 'utf8');
const dash = readFileSync(new URL('../Dashboard.html', import.meta.url), 'utf8');

test('no attribute selector pads KPI inner rows as cards', () => {
  const rules = css.split('\n').filter(l => !l.trim().startsWith('*') && !l.includes('Root cause'));
  assert.equal(rules.some(l => l.includes('[class*="kpi"]')), false);
  assert.equal(rules.some(l => l.includes('[class*="kpis"]')), false);
});

test('KPI card compact, icon inside, tight value/foot', () => {
  assert.match(css, /body\.aq-shell \.kpi\{display:flex;flex-direction:column;gap:3px;height:auto;min-height:0/);
  assert.match(css, /body\.aq-shell \.kpi-icon\{flex:0 0 30px;width:30px;height:30px;margin:0 0 0 auto!important;padding:0!important/);
  assert.match(css, /body\.aq-shell \.kpi-value\{padding:0!important;margin:2px 0 0!important/);
  assert.match(css, /body\.aq-shell \.kpi-top\{[^}]*padding:0!important/);
});

test('mobile KPI 2-col compact', () => {
  assert.match(css, /@media\(max-width:900px\)\{\s*body\.aq-shell \.kpis\{grid-template-columns:repeat\(2,minmax\(0,1fr\)\)!important/);
  assert.match(css, /body\.aq-shell \.kpi-icon\{flex-basis:26px;width:26px;height:26px/);
});

test('dashboard uses bumped css and keeps 8 KPI cards', () => {
  assert.match(dash, /aquanic-ui\.css\?v=20261224-17/);
  assert.equal((dash.match(/class="kpi"/g) || []).length, 8);
});
