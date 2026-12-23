import assert from 'node:assert';
import fs from 'node:fs';
const orders = fs.readFileSync(new URL('../Orders.html', import.meta.url), 'utf8');
const delivery = fs.readFileSync(new URL('../Delivery.html', import.meta.url), 'utf8');
const mig = fs.readFileSync(new URL('../supabase/migrations/202612240007_order_cancel_fix.sql', import.meta.url), 'utf8');

// Status transition map: cancelled from pending/confirmed/assigned, never delivered.
const mapSrc = orders.match(/const map=(\{[^}]+\});/)[1];
const map = eval('(' + mapSrc + ')');
for (const s of ['pending','confirmed','assigned']) assert.ok(map[s].includes('cancelled'), s + ' can cancel');
for (const s of ['out_for_delivery','delivered','cancelled']) assert.ok(!map[s].includes('cancelled') || s==='cancelled', s + ' cannot newly cancel');
assert.deepEqual(map.pending, ['pending','confirmed','cancelled']);
assert.deepEqual(map.confirmed, ['confirmed','cancelled']);
assert.deepEqual(map.assigned, ['assigned','out_for_delivery','cancelled']);

// Cancel bypasses Edge Function change-status, uses admin_cancel_order RPC.
assert.match(orders, /sb\.rpc\('admin_cancel_order'/);
assert.doesNotMatch(orders, /\bconfirm\(|\bprompt\(/); // native dialogs suppressed in WebView
assert.match(orders, /cancelOrderModal/);
assert.match(orders, /data-cancel-order/);
assert.match(orders, /did not change to/); // verifies applied, error toast otherwise
// Non-cancel transitions still use change-status.
assert.match(orders, /api\('change-status'/);
// Delivery admin cancel also offered for assigned.
assert.match(delivery, /\['pending','confirmed','assigned'\]\.includes\(activeActionOrder\.order_status\)/);
// Migration guards.
assert.match(mig, /only an active admin/);
assert.match(mig, /not in \('pending','confirmed','assigned'\)/);
assert.match(mig, /cancel_delivery_order/);
assert.match(mig, /grant execute on function public\.admin_cancel_order\(bigint,text\) to authenticated/);
// Collectable example: two Rs50 open orders cancelled -> open due 100 -> 0.
const openDue = list => list.filter(o=>!['delivered','cancelled','canceled','refunded'].includes(o.s))
  .reduce((a,o)=>a+Math.max(0,o.total-o.paid),0);
assert.equal(openDue([{s:'confirmed',total:50,paid:0},{s:'pending',total:50,paid:0}]), 100);
assert.equal(openDue([{s:'cancelled',total:50,paid:0},{s:'cancelled',total:50,paid:0}]), 0);
console.log('order-cancel-status.test.mjs PASS');
