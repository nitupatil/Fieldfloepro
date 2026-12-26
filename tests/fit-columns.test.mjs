import test from 'node:test'; import assert from 'node:assert'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8');
test('tables fit viewport: no min-width overflow, fixed layout',()=>{
  assert.match(css,/FIT COLUMNS v9/);
  assert.match(css,/html body\.aq-shell table,html body\.aq-transitions table\{[\s\S]*?min-width:0!important;[\s\S]*?table-layout:fixed!important/);
  assert.match(css,/overflow-x:hidden!important/);
  const widths=[...css.matchAll(/orders-table t[hd]:nth-child\(\d\)\{width:(\d+)%!important\}/g)].map(m=>+m[1]);
  assert.ok(widths.length>=8);
  assert.equal(widths.slice(-8).reduce((a,b)=>a+b,0),100);
});
test('cache v10',()=>{assert.match(fs.readFileSync('Orders.html','utf8'),/20261226-24/)});
