// Harness: POS saved-address dropdown text + floor apply.
// Run: node tests/pos-address-dropdown.test.mjs
import { readFileSync } from 'node:fs';
import assert from 'node:assert';
const html = readFileSync(new URL('../POS.html', import.meta.url), 'utf8');
const grab = (re) => { const m = html.match(re); assert.ok(m, re); return m[0]; };
const code = [
  grab(/const GENERIC_ADDRESS_LABELS=[\s\S]*?;\n/),
  grab(/function displayAddressLabel\(label\)\{[\s\S]*?\n\}/),
  grab(/function savedAddressOptionText\(a\)\{[\s\S]*?\n\}/),
  'let savedAddressesById=new Map();let newAddressState={address:"x"},posMapValue={latitude:1},committedSavedAddressId="";',
  grab(/function savedAddressSelection\(\)\{[\s\S]*?\n\}/),
  grab(/function applySavedAddress\(\)\{[\s\S]*?\n\}/),
].join('\n');
// Stubs for DOM/helpers used by applySavedAddress.
const fields = { address:{value:''}, floor:{value:'3'}, lift:{value:'true'},
  savedAddress:{ value:'1', selectedOptions:[{value:'1',dataset:{}}] } };
const $ = id => fields[id];
const intNonNeg = v => Math.trunc(Math.max(0, Number(v) || 0));
const esc = s => String(s ?? '');
let resets = 0, updates = 0, summaries = 0;
const resetManualHandling = () => resets++;
const updateDeliveryTotal = () => updates++;
const updateAddressSummary = () => summaries++;
const api = new Function('$','intNonNeg','esc','resetManualHandling','updateDeliveryTotal','updateAddressSummary',
  code + '; return {displayAddressLabel,savedAddressOptionText,applySavedAddress,setMap:m=>{savedAddressesById=m},getState:()=>({newAddressState,posMapValue,committedSavedAddressId})};'
)($, intNonNeg, esc, resetManualHandling, updateDeliveryTotal, updateAddressSummary);

// Generic source labels never shown; meaningful labels kept.
for (const g of ['Public order','Order delivery','Order','POS','Delivery','',null])
  assert.equal(api.displayAddressLabel(g), 'Saved address', String(g));
assert.equal(api.displayAddressLabel('Home'), 'Home');
assert.equal(api.displayAddressLabel(' Office '), 'Office');

// Option text distinguishes duplicates by address + floor/lift.
const home = {address_id:1,address_label:'Home',full_address:'Flat 1, MG Road, Pune',floor_number:0,lift_available:false,is_default:true};
const pub1 = {address_id:2,address_label:'Public order',full_address:'Shop 4, FC Road, Pune',floor_number:3,lift_available:true};
const pub2 = {address_id:3,address_label:'Public order',full_address:'House 9, Baner, Pune',floor_number:1,lift_available:false};
assert.equal(api.savedAddressOptionText(home), '★ Home — Flat 1, MG Road, Pune · Floor 0 · Lift No');
assert.equal(api.savedAddressOptionText(pub1), 'Saved address — Shop 4, FC Road, Pune · Floor 3 · Lift Yes');
assert.notEqual(api.savedAddressOptionText(pub1), api.savedAddressOptionText(pub2));
assert.ok(api.savedAddressOptionText({address_label:'Order delivery',full_address:'x'.repeat(80),floor_number:2}).includes('…'));

// Floor bug: initial apply of default Home (floor 0) overwrites stale floor 3.
api.setMap(new Map([[String(home.address_id),home],[String(pub1.address_id),pub1]]));
fields.savedAddress.value='1'; fields.savedAddress.selectedOptions=[{value:'1',dataset:{}}];
api.applySavedAddress();
assert.equal(fields.address.value, home.full_address);
assert.equal(fields.floor.value, '0');
assert.equal(fields.lift.value, 'false');
// Selecting another address applies its floor/lift.
fields.savedAddress.selectedOptions=[{value:'2',dataset:{}}];
api.applySavedAddress();
assert.equal(fields.floor.value, '3'); assert.equal(fields.lift.value, 'true');
// New address resets floor/lift instead of keeping previous.
fields.savedAddress.selectedOptions=[{value:'',dataset:{}}];
api.applySavedAddress();
assert.equal(fields.address.value,''); assert.equal(fields.floor.value,'0'); assert.equal(fields.lift.value,'false');
// Saved selection clears any new-address popup override.
assert.equal(api.getState().newAddressState, null);
assert.equal(api.getState().posMapValue, null);
assert.ok(summaries >= 3);
console.log('PASS pos-address-dropdown: generic labels hidden, duplicates distinguishable, floor/lift apply + reset, override cleared');
