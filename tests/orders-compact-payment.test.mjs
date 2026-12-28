import {test} from 'node:test';import assert from 'node:assert';import {readFileSync} from 'node:fs';
const o=readFileSync('Orders.html','utf8');
const sql=readFileSync('supabase/migrations/202612280001_admin_set_order_payment.sql','utf8');
test('payment status changeable for non-cancelled orders',()=>{
 assert.ok(o.includes('admin_set_order_payment'));
 assert.ok(o.includes('Mark as unpaid')&&o.includes('Change received amount'));
 assert.ok(!o.includes("can=o.order_status==='delivered'"),'no delivered-only gate');
 assert.ok(sql.includes('admin_set_order_payment')&&sql.includes("'cancelled','refunded'"));
});
test('tabs below sticky header, compact icon top, dark borders',()=>{
 assert.ok(o.includes('#aq-shell header.topbar{position:sticky!important'));
 assert.ok(o.includes('aq-icon-only')&&o.includes('insertBefore(_kpis,_acts)'));
 assert.ok(o.includes('border:1px solid #b6c2d4!important'));
});
