import assert from 'node:assert';
import fs from 'node:fs';
const orders = fs.readFileSync(new URL('../Orders.html', import.meta.url), 'utf8');
const delivery = fs.readFileSync(new URL('../Delivery.html', import.meta.url), 'utf8');
// No native dialogs in cancel flows (suppressed in embedded/WebView browser).
assert.doesNotMatch(orders, /\bconfirm\(|\bprompt\(/);
assert.doesNotMatch(delivery, /window\.confirm\(/);
// In-page modal: accessible, required note with default, keep/cancel buttons.
assert.match(orders, /role="dialog" aria-modal="true"/);
assert.match(orders, /Cancelled by admin from Orders/);
assert.match(orders, /Keep order/);
assert.match(orders, /id="cancelOrderSubmit"/);
assert.match(orders, /Cancellation note is required/);
// Amounts shown: paid + deposit charged/due.
assert.match(orders, /Amount received \(paid\)/);
assert.match(orders, /Jar deposit charged/);
// Dropdown opens modal without reverting first; keep reverts, success doesn't.
assert.match(orders, /openCancelOrder\(order,sel\);/);
assert.match(orders, /if\(cancelOrderState\?\.sel&&!cancelOrderState\.done\)cancelOrderState\.sel\.value=cancelOrderState\.oldStatus/);
// RPC + verify cancelled after reload + error surfaced in modal and toast.
assert.match(orders, /sb\.rpc\('admin_cancel_order',\{p_order_id:Number\(order\.order_id\),p_note:note\}\)/);
assert.match(orders, /after\.order_status!=='cancelled'/);
assert.match(orders, /err\.textContent=e\.message/);
// Explicit Cancel order buttons desktop + mobile (two render sites).
assert.equal((orders.match(/data-cancel-order="/g)||[]).length, 3); // desktop + mobile + reference statSel
assert.match(orders, /isCancellableOrder=o=>\['pending','confirmed','assigned'\]/);
// Modal created once, listeners bound once inside ensureCancelModal.
assert.match(orders, /if\(m\)return m;/);
assert.equal((orders.match(/cancelOrderSubmit'\)\.onclick/g)||[]).length, 1);
// Delivery cancel: in-page form, no confirm, RPC retained.
assert.match(delivery, /db\.rpc\('cancel_delivery_order'/);
console.log('cancel-modal.test.mjs PASS');
