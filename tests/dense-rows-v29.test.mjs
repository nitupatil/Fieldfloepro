import {test} from 'node:test';import assert from 'node:assert';import {readFileSync} from 'node:fs';
test('v29 dense rows, no overlap, jars widened',()=>{
 const css=readFileSync('assets/aquanic-ui.css','utf8');
 assert.ok(css.includes('v29 DENSE ROWS'));
 assert.ok(css.includes('height:41px!important'));
 assert.ok(css.includes('table.orders-table th:nth-child(8){width:10%'));
 assert.ok(css.includes('.aq-float-actions,\n html body#aq-shell.aq-shell .aq-dashboard-floats{display:none'));
 assert.ok(css.includes('#exportCsvTop{display:none'));
 assert.ok(css.includes('background:#eef3fb!important;opacity:1'));
 const o=readFileSync('Orders.html','utf8');
 assert.ok(o.includes('All statuses')&&o.includes('All payments')&&o.includes('Search order'));
 assert.ok(o.includes('data-view')&&o.includes('data-pay')); // Orders now uses its own reference UI, not shared cache
});
