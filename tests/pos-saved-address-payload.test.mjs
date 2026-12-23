// Harness: POS order payload for saved vs new address.
// Extracts buildOrderRpcPayload from POS.html and asserts a saved-address
// order sends address text only -- no label, no address_id -- so the server
// label-uniqueness check (removed by migration 202612240004) cannot reject
// reuse of "Address 1", and ordering twice sends identical payloads.
// Run: node tests/pos-saved-address-payload.test.mjs
import { readFileSync } from 'node:fs';
import assert from 'node:assert';

const html = readFileSync(new URL('../POS.html', import.meta.url), 'utf8');
const m = html.match(/function buildOrderRpcPayload\(o\)\{[\s\S]*?\n\}/);
assert.ok(m, 'buildOrderRpcPayload not found in POS.html');
const buildOrderRpcPayload = new Function(`${m[0]}; return buildOrderRpcPayload;`)();

const base = {
  name: 'TEST QA Customer', mobile: '9000000002',
  address: 'TEST QA Address, Pune', floor: 0, lift: false,
  items: [{ product_id: 1, quantity: 1, filled_jars_delivered: 1, empty_jars_received: 0 }],
  notes: null, financialItems: [{ product_id: 1, quantity: 1, unit_price: 50 }],
  subtotal: 50, deliveryCharge: 0, discount: 0, total: 50,
  deposit: 0, depositQty: 0, emptyJars: 0,
};

// Saved Address 1 selected (address_id known in UI, must not be sent).
const saved1 = buildOrderRpcPayload({ ...base, savedAddressId: '7' });
const saved2 = buildOrderRpcPayload({ ...base, savedAddressId: '7' }); // order twice
// New address typed manually.
const fresh = buildOrderRpcPayload({ ...base, savedAddressId: null });

for (const [label, payload] of [['saved#1', saved1], ['saved#2', saved2], ['new', fresh]]) {
  assert.equal(payload.p_full_address, 'TEST QA Address, Pune', label);
  assert.equal(payload.p_total_amount, 50, label);
  assert.ok(!('p_address_label' in payload), `${label}: must not send a label`);
  assert.ok(!('p_address_id' in payload), `${label}: RPC has no address_id param`);
  assert.ok(!JSON.stringify(payload).includes('Address 1'), `${label}: label text must not leak into payload`);
}
assert.deepEqual(saved1, saved2, 'ordering twice with saved address sends identical payload');
assert.deepEqual(saved1, fresh, 'saved and new address payloads differ only by address text');
console.log('PASS pos-saved-address-payload: saved x2 == new, no label/address_id sent');
