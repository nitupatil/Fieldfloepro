import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
const css = fs.readFileSync(new URL('../assets/aquanic-ui.css', import.meta.url), 'utf8');
const accounts = fs.readFileSync(new URL('../Accounts.html', import.meta.url), 'utf8');
test('statement polish v24: no empty filter strip, wider particulars, sublabels visible', () => {
  assert.match(css, /STATEMENT POLISH v24/);
  // whole injected filter row hidden, not just its selects
  assert.match(css, /\.stmt-table tr\.aq-filter-row\{display:none!important\}/);
  // sticky header sizes to two lines so Debit/Credit sublabels are not clipped
  assert.match(css, /\.stmt-table thead th\{height:auto!important;min-height:46px!important;white-space:normal!important/);
  // Particulars 46%, Debit/Credit 12% each (desktop)
  assert.match(css, /\.stmt-table td:nth-child\(2\)\{width:46%!important\}/);
  assert.match(css, /\.stmt-table td:nth-child\(4\)\{width:12%!important\}/);
  assert.match(accounts, /aquanic-ui\.css\?v=20261226-24/);
  // sublabels still rendered in the statement headers
  assert.match(accounts, /Debit \(₹\)<small>Added to due<\/small>/);
  assert.match(accounts, /Credit \(₹\)<small>Paid \/ reduced<\/small>/);
});
