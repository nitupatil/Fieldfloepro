// Harness: POS + Delivery POS new-address popup simplification.
// Main form = saved dropdown (POS) / one-line summary + Add button only;
// search, paste-Google-link, pin, address, label/floor/lift live in popup.
// Run: node tests/pos-address-popup.test.mjs
import { readFileSync } from 'node:fs';
import assert from 'node:assert';
const read = f => readFileSync(new URL('../' + f, import.meta.url), 'utf8');
const pos = read('POS.html'), del = read('Delivery.html'), maps = read('assets/aquanic-maps.js');

// POS main form: dropdown + summary + Add/Change, no inline picker/address/floor/lift inputs.
for (const id of ['savedAddress', 'addressSummary', 'addNewAddressBtn', 'changeAddressBtn'])
  assert.ok(pos.includes(`id="${id}"`), 'POS missing #' + id);
assert.ok(pos.includes('＋ Add new address'));
assert.ok(!pos.includes('posMapToggle') && !pos.includes('posMapBox'), 'POS inline map toggle removed');
assert.ok(pos.includes('<input type="hidden" id="address">'), 'POS committed address hidden');
assert.ok(pos.includes('<input type="hidden" id="floor" value="0">'));
assert.ok(pos.includes('<input type="hidden" id="lift" value="false">'));

// POS popup: accessible dialog, picker host, address/label/floor/lift, Cancel/Use.
for (const id of ['newAddressModal', 'posMapHost', 'newAddressText', 'newAddressLabel',
  'newAddressFloor', 'newAddressLift', 'newAddressCoords', 'cancelNewAddress', 'useNewAddress'])
  assert.ok(pos.includes(`id="${id}"`), 'POS popup missing #' + id);
assert.ok(pos.includes('role="dialog" aria-modal="true" aria-labelledby="newAddressTitle"'));
assert.ok(pos.includes('>Add new address</h2>') && pos.includes('>Use this address</button>'));
for (const label of ['>Address</option>', '>Home</option>', '>Office</option>'])
  assert.ok(pos.includes(label), 'POS label option ' + label);
// Popup order in markup: picker (search/paste/pin) before address text before label/floor/lift.
assert.ok(pos.indexOf('id="posMapHost"') < pos.indexOf('id="newAddressText"'));
assert.ok(pos.indexOf('id="newAddressText"') < pos.indexOf('id="newAddressLabel"'));
// Mobile full-screen sheet + desktop dialog.
assert.ok(pos.includes('@media(max-width:640px)') && pos.includes('height:100dvh'));
// Wiring: dropdown New opens popup, saved clears override, Escape/backdrop cancel, coords persist.
assert.ok(pos.includes("if(!$('savedAddress').value){openNewAddressPopup(false);return}"));
assert.ok(pos.includes('newAddressState=null;posMapValue=null;committedSavedAddressId='));
assert.ok(pos.includes("e.key==='Escape'") && pos.includes("e.target===$('newAddressModal')"));
assert.ok(pos.includes('closeNewAddressPopup(true)'), 'cancel restores saved selection');
assert.ok(pos.includes('newAddressState&&posMapValue&&posMapValue.latitude!=null?posMapValue'));
assert.ok(pos.includes('persistOrderLocation(db,orderId,loc)'));
// Manual-only address still usable: Use validates text only, never requires a pin.
assert.ok(pos.includes("if(address.length<5){$('newAddressError')"));
assert.ok(!/useNewAddress[\s\S]{0,600}latitude==null\)\{[^}]*return/.test(pos), 'pin must not block Use');

// Delivery POS: same summary + popup, no inline address/map/floor/lift.
for (const id of ['posAddressSummary', 'posAddNewAddressBtn', 'posChangeAddressBtn',
  'posAddrModal', 'posAddrHost', 'posAddrText', 'posAddrLabel', 'posAddrFloor',
  'posAddrLift', 'posCancelNewAddress', 'posUseNewAddress'])
  assert.ok(del.includes(`id="${id}"`), 'Delivery missing #' + id);
assert.ok(!del.includes('posMapToggle') && !del.includes('posMapBox'), 'Delivery inline map removed');
assert.ok(del.includes('<input type="hidden" id="posAddress">'));
assert.ok(del.includes('role="dialog" aria-modal="true" aria-labelledby="posAddrTitle"'));
assert.ok(del.includes('posNewAddressState=null;posMapValue=null;posSavedLoc='),
  'choosing a saved customer clears popup override');
assert.ok(del.includes('const orderLoc=posNewAddressState?posMapValue:posSavedLoc'));
assert.ok(del.includes('persistOrderLocation(db,newOrderId,orderLoc)'));

// Shared picker order: current location, search, paste Google link, then map canvas; reset replaces draft.
const order = ['box.append(currentBtn', 'searchRow, results);', 'box.append(pasteRow);', 'box.append(canvas, status);']
  .map(s => maps.indexOf(s));
assert.ok(order[0] > -1 && order[0] < order[1] && order[1] < order[2] && order[2] < order[3], 'picker field order');
assert.ok(maps.includes('📍 Use my current location'));
assert.ok(maps.includes('reset: reset') && maps.includes('Replace (not merge)'));
assert.ok(maps.includes("pasteInput.placeholder = 'Or paste Google Maps link'"));

console.log('PASS pos-address-popup: POS + Delivery summary-only form, popup search/paste/pin/address/label/floor/lift, cancel/Escape, coords persist');
