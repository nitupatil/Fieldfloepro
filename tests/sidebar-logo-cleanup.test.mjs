import test from 'node:test';import assert from 'node:assert/strict';import fs from 'node:fs';
const read=f=>fs.readFileSync(new URL('../'+f,import.meta.url),'utf8');
const pages=['Dashboard','Orders','POS','Customers','Delivery','Map','Inventory','Accounts','Reports','Settings','Coupons','EmployeeSetup','Reorder','Calendar','WhatsApp'];
test('no redundant workspace block in any sidebar',()=>{
 for(const p of pages){const s=read(p+'.html');
  assert.ok(!s.includes('<div class="workspace">'),p+' workspace block');
  assert.ok(!s.includes('Business workspace</small>'),p+' business workspace');
  assert.ok(s.includes('assets/aquanic-logo.svg'),p+' logo');
  assert.ok(s.includes('aquanic-ui.css?v=20261224-20'),p+' css v16');}
});
test('logo on white card, menu shifted up, collapsed kept',()=>{
 const css=read('assets/aquanic-ui.css');
 assert.match(css,/\.sidebar \.aq-brand\{[^}]*background:#fff;border-radius:13px/);
 assert.match(css,/\.sidebar \.workspace\{display:none!important\}/);
 assert.match(css,/\.sidebar\{padding-top:10px!important\}/);
 assert.match(css,/\.sidebar \.nav\{margin-top:0!important\}/);
 assert.match(css,/\.sidebar\.collapsed \.aq-brand-sub\{display:none\}/);
});
