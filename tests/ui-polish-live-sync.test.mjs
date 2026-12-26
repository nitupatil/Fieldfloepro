import test from 'node:test';import assert from 'node:assert/strict';import fs from 'node:fs';
const read=f=>fs.readFileSync(new URL('../'+f,import.meta.url),'utf8');
const pages=['Dashboard','Orders','POS','Customers','Delivery','Map','Inventory','Accounts','Reports','Settings','Coupons','EmployeeSetup','Reorder','Calendar','WhatsApp','index','publicorder','404'];
test('visible branding is Aquanic, logo present, no Fieldflow titles',()=>{
 for(const p of pages){const s=read(p+'.html');assert.ok(!/<title>[^<]*Fieldflow/i.test(s),p+' title');assert.ok(!s.includes('FIELD<span>FLOW</span>'),p+' brand')}
 for(const p of ['Dashboard','Orders','Customers','Accounts','Settings'])assert.ok(read(p+'.html').includes('assets/aquanic-logo.svg'),p+' logo');
 assert.ok(read('shop/index.html').includes('aquanic-logo.svg'));
 assert.ok(fs.existsSync(new URL('../assets/aquanic-icon.svg',import.meta.url)));
});
test('orders parallel load, skeleton, render limit 50 + show more, debounce',()=>{
 const s=read('Orders.html');
 assert.match(s,/Promise\.all\(\[api\('list-delivery-staff'\),loadOrders\(\)\]\)/);
 assert.match(s,/Promise\.all\(\[api\('list-orders'\),sb\.from\('customer_account_entries'\)/);
 assert.ok(s.includes('ordersRenderLimit=50')&&s.includes('ordersShowMore')&&s.includes('aq-skeleton'));
 assert.match(s,/setTimeout\(renderOrders,id==='search'\?180:0\)/);
});
test('realtime filtered tables, fallback poll, live dot',()=>{
 const o=read('Orders.html');
 assert.ok(o.includes("aquanic-live-orders")&&o.includes("'order_payments'")&&o.includes('__aqPollTimer')&&o.includes('aq-live-status'));
 assert.ok(read('assets/aquanic-ui.js').includes('aqLiveDot'));
 assert.ok(read('supabase/migrations/202612240010_realtime_publication.sql').includes('supabase_realtime'));
});
test('asset version bumped',()=>{assert.ok(read('Orders.html').includes('aquanic-ui.css?v=20261226-24'))});
