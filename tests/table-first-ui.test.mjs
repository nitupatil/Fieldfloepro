import test from 'node:test';import assert from 'node:assert/strict';import fs from 'node:fs';
const read=f=>fs.readFileSync(new URL('../'+f,import.meta.url),'utf8');
const css=read('assets/aquanic-ui.css'),js=read('assets/aquanic-ui.js');
test('sidebar icon rail default, hover tooltip only, pin toggle, preference',()=>{
 assert.match(js,/localStorage\.getItem\('aqSidebar'\)/);
 assert.match(js,/applyRail\(pref !== 'expanded'\)/);
 assert.ok(js.includes('aq-rail-toggle')&&js.includes('a.dataset.aqTip = name'));
 assert.match(css,/\.sidebar\.collapsed\{width:68px/);
 assert.ok(!css.includes('.sidebar.collapsed:hover'));
 assert.match(css,/margin-left:68px/);
});
test('summary is small one-line strip chips',()=>{
 assert.match(css,/\.order-kpis>\.order-kpi/);
 assert.match(css,/min-height:32px/);
 assert.match(css,/\.kpi \.kpi-icon\{display:none/);
 assert.match(css,/overflow-x:auto/);
});
test('excel table grid + column filter row wiring',()=>{
 assert.match(css,/border-collapse:collapse/);
 assert.match(css,/tr\.aq-filter-row th/);
 assert.ok(js.includes('aq-col-filter')&&js.includes('applyColFilters')&&js.includes('aq-filter-clear'));
 assert.ok(js.includes('Filter by '));
 assert.match(css,/aq-row-due/);assert.match(css,/aq-row-paid/);
});
test('asset version 17',()=>{assert.ok(read('Orders.html').includes('aquanic-ui.css?v=20261224-20'));assert.ok(read('Orders.html').includes('aquanic-ui.js?v=20261224-20'))});
