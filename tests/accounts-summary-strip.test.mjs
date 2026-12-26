import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
const css = fs.readFileSync('assets/aquanic-ui.css', 'utf8');
const acc = fs.readFileSync('Accounts.html', 'utf8');
test('accounts summary strip fits: grid, no h-scroll', () => {
  assert.match(css, /ACCOUNTS SUMMARY STRIP FIT v12/);
  assert.match(css, /body\.aq-accounts \.kpis\{display:grid!important;grid-template-columns:repeat\(4,minmax\(0,1fr\)\)!important;flex-wrap:wrap!important;overflow-x:hidden!important/);
});
test('labels ellipsize, value whole, detail own line', () => {
  assert.match(css, /body\.aq-accounts \.kpis>\.kpi\{[^}]*flex-wrap:wrap!important;[^}]*min-width:0!important;[^}]*overflow:hidden!important/);
  assert.match(css, /body\.aq-accounts \.kpi small\{[^}]*min-width:0!important;overflow:hidden!important;text-overflow:ellipsis!important;white-space:nowrap!important/);
  assert.match(css, /body\.aq-accounts \.kpi strong\{flex:0 0 auto!important;white-space:nowrap!important/);
  assert.match(css, /body\.aq-accounts \.kpi span\{flex:1 1 100%!important;[^}]*text-overflow:ellipsis!important/);
  assert.match(css, /body\.aq-accounts \.statement-summary\{[^}]*overflow-x:hidden!important/);
});
test('kpi labels carry hover titles, cache v12', () => {
  assert.match(acc, /<small title="Staff commission pending">/);
  assert.match(acc, /<span title="Excl\. jar deposits/);
  assert.match(acc, /aquanic-ui\.css\?v=20261226-23/);
});
