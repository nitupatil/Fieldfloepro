import {test} from 'node:test';import assert from 'node:assert';import {readFileSync} from 'node:fs';
const o=readFileSync('Orders.html','utf8');
test('Orders reference UI: eye popup, payment dropdown, full mobile menu',()=>{
 assert.ok(o.includes('data-view')&&o.includes('viewModal')&&o.includes('Items and bill'));
 assert.ok(o.includes('data-pay')&&o.includes('Mark as paid')&&o.includes('Record part payment'));
 assert.ok(o.includes('width:100vw!important')&&o.includes('erp-nav')&&o.includes('m-order-card'));
 assert.ok(!o.includes('aquanic-ui.js?v=')&&!o.includes('aquanic-ui.css?v='),'shared shell must not hide Orders topbar/menu');
 for(const id of ['ordersBody','ordersCards','search','statusFilter','paymentFilter','dateFilter','clearFilters','exportCsv','refreshBtn','menuBtn'])assert.ok(o.includes('id="'+id+'"'),id);
});
