import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
const css = fs.readFileSync(new URL('../assets/aquanic-ui.css', import.meta.url), 'utf8');
const accounts = fs.readFileSync(new URL('../Accounts.html', import.meta.url), 'utf8');
test('statement detail v13 readable full width', () => {
  assert.match(css, /STATEMENT DETAIL FIT v13/);
  assert.match(css, /#detailModal\{left:68px!important;width:calc\(100% - 68px\)/);
  assert.match(css, /#detailModal tbody tr\{height:auto/);
  assert.match(css, /#detailModal td br\{display:inline/);
  assert.match(css, /body:has\(#detailModal\.show\) \.aq-float-actions\{display:none/);
  assert.match(css, /statement-summary\{display:grid!important;grid-template-columns:repeat\(auto-fit,minmax\(180px,1fr\)\)/);
  assert.match(accounts, /aquanic-ui\.css\?v=20261226-14/);
  // customer/staff/supplier statement entry points still present
  assert.match(accounts, /customerLedger/);
  assert.match(accounts, /staffLedger/);
  assert.match(accounts, /supplierLedger/);
});
