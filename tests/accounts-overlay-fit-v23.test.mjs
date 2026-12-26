import test from 'node:test';import assert from 'node:assert';import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8');
const acc=fs.readFileSync('Accounts.html','utf8');
test('accounts v23 overlay above topbar, statement fit, pills, kpi, collapsed tagline',()=>{
 assert.match(css,/v23 ACCOUNTS OVERLAY/);
 assert.match(css,/\.screen\{[^}]*z-index:980!important/);
 assert.match(css,/#detailModal\{z-index:990!important/);
 assert.match(css,/aq-side-collapsed \.sidebar \.aq-brand-sub/);
 assert.match(css,/\.toolbar \.pill\{[^}]*width:auto!important/);
 assert.match(css,/#home \.kpi small\{[^}]*white-space:normal!important/);
 assert.match(css,/\.panel th,[\s\S]*?white-space:normal!important/);
 assert.match(css,/has\(\.screen\.open\) \.aq-float-actions/);
 assert.match(css,/\.screenbody\{padding:12px 16px 40px!important/);
 assert.ok(acc.includes('aquanic-ui.css?v=20261226-24'));
});
test('bank statement format customer/staff/supplier + summary cards',()=>{
 const css2=fs.readFileSync('assets/aquanic-ui.css','utf8');
 assert.match(acc,/ACCOUNT STATEMENT/); assert.match(acc,/STAFF ACCOUNT STATEMENT/); assert.match(acc,/SUPPLIER ACCOUNT STATEMENT/);
 assert.match(acc,/Opening balance/); assert.match(acc,/Added to due/); assert.match(acc,/Paid \/ reduced/);
 assert.match(acc,/Total debit · added to due/); assert.match(acc,/Total credit · paid \/ reduced/);
 assert.match(acc,/stmt-opening/); assert.doesNotMatch(acc,/rows\.join\(''\)[\s\S]{0,40}\.reverse\(\)/);
 assert.match(css2,/BANK-STATEMENT FORMAT/); assert.match(css2,/\.stmt-debit\{color:#c62828/); assert.match(css2,/\.stmt-credit\{color:#1b8a4b/);
 assert.match(css2,/#home \.kpi\{background:#fff!important;border:1px solid #d7e1ef!important;border-top:4px/);
});
