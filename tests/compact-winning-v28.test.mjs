import {test} from 'node:test';import assert from 'node:assert';import {readFileSync} from 'node:fs';
const pages=["Accounts.html","Calendar.html","Coupons.html","Customers.html","Dashboard.html","Delivery.html","EmployeeSetup.html","Inventory.html","Map.html","Orders.html","POS.html","Reorder.html","Reports.html","Settings.html","WhatsApp.html"];
test('v28 body id + cache on shell pages',()=>{for(const f of pages){const s=readFileSync(f,'utf8');assert.ok(s.includes('<body id="aq-shell"'),f);assert.ok(f==='Orders.html'||s.includes('20261227-30'),f);}}); // Orders exempt: own reference UI
test('v28 winning selectors present',()=>{const css=readFileSync('assets/aquanic-ui.css','utf8');
 assert.ok(css.includes('body#aq-shell.aq-shell .order-kpi'));
 assert.ok(css.includes('.orders-panel>.orders-toolbar'));
 assert.ok(css.includes('grid-template-rows:auto minmax(0,1fr) auto'));
 assert.ok(css.includes('table.orders-table{table-layout:fixed'));
 assert.ok(css.includes('.aq-float-new,html body#aq-shell.aq-shell .aq-float-add{display:none'));});
