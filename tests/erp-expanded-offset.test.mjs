import test from 'node:test'; import assert from 'node:assert/strict'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8');
test('v20 main offset beats old :has 208px rule in both sidebar states',()=>{
 // old rule that caused the 24px overlay is still present earlier in file
 assert.match(css,/:has\(\.sidebar:not\(\.collapsed\)\) \.main[^{]*\{margin-left:208px!important\}/);
 const v20=css.slice(css.indexOf('v20 EXPANDED SIDEBAR MAIN OFFSET FIX'));
 assert.ok(v20.length>0,'v20 block present');
 // 4-class :has selectors set margin/width from --aq-side (232 expanded / 68 collapsed)
 assert.match(v20,/html body\.aq-shell\.aq-erp-v18:has\(\.sidebar\) \.main,/);
 assert.match(v20,/margin-left:var\(--aq-side\)!important;/);
 assert.match(v20,/width:calc\(100% - var\(--aq-side\)\)!important;/);
 assert.match(v20,/\.main\.expanded/);
});
test('v20 tables fit remaining width, no h-scroll; accounts screens follow sidebar',()=>{
 const v20=css.slice(css.indexOf('v20 EXPANDED SIDEBAR MAIN OFFSET FIX'));
 assert.match(v20,/\.table-scroll,[\s\S]*?overflow-x:hidden!important/);
 assert.match(v20,/:has\(\.sidebar\) table\{[\s\S]*?table-layout:fixed!important/);
 assert.match(v20,/aq-accounts\.aq-erp-v18:has\(\.sidebar\) \.screen,[\s\S]*?left:var\(--aq-side\)!important/);
 assert.match(fs.readFileSync('Orders.html','utf8'),/aquanic-ui\.css\?v=20261226-20/);
});
