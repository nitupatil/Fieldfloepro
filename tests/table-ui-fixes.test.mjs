import test from 'node:test';import assert from 'node:assert/strict';import fs from 'node:fs';
const read=f=>fs.readFileSync(new URL('../'+f,import.meta.url),'utf8');
const css=read('assets/aquanic-ui.css'),js=read('assets/aquanic-ui.js');
test('icon rail uses droplet icon on white, full logo on hover expand',()=>{
 assert.match(css,/\.sidebar\.collapsed \.aq-logo\{\s*content:url\("aquanic-icon\.svg"\)/);
 assert.match(css,/\.sidebar\.collapsed:hover \.aq-logo\{\s*content:url\("aquanic-logo\.svg"\)/);
 assert.match(css,/\.sidebar\.collapsed \.aq-brand\{\s*background:#fff/);
 assert.match(css,/width:40px!important/);
});
test('page Clear filters also clears column filters and reapplies',()=>{
 assert.ok(js.includes("'#clearFilters, [data-clear-filters], .clear-filters'"));
 assert.ok(js.includes('clearColFilters'));
 assert.match(js,/querySelectorAll\('table\[data-aq-filter-row\]'\)\.forEach\(clearColFilters\)/);
});
test('showing count updates with column-filtered visible rows',()=>{
 assert.ok(js.includes('updateShowingCount'));
 assert.ok(js.includes("'Showing ' + visible + ' of ' + total"));
 assert.ok(js.includes('ordersShowing'));
});
test('sticky filter row sits below measured heading height',()=>{
 assert.match(css,/tr\.aq-filter-row th\{\s*height:33px;box-sizing:border-box;top:var\(--aq-head-h,32px\)/);
 assert.ok(js.includes("setProperty('--aq-head-h'"));
 assert.match(css,/thead tr:not\(\.aq-filter-row\) th\{/);
});
test('dashboard chips one-line strip, detail tooltip only',()=>{
 assert.match(css,/flex-wrap:nowrap!important;overflow-x:auto/);
 assert.match(css,/\.kpi \.kpi-foot\{display:none!important\}/);
 assert.ok(js.includes('chip.title = text'));
});
test('asset version 18',()=>{assert.ok(read('Orders.html').includes('aquanic-ui.css?v=20261224-18'));assert.ok(read('Orders.html').includes('aquanic-ui.js?v=20261224-18'))});
