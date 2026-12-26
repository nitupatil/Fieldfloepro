import test from 'node:test';import assert from 'node:assert';import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8'),js=fs.readFileSync('assets/aquanic-ui.js','utf8');
test('v16 mobile fit',()=>{for(const s of ['MOBILE FIX v16','aspect-ratio:1/1','grid-template-columns:repeat(4,minmax(0,1fr))','.aq-mobile-search{display:none','.aq-float-actions{display:none','#summaryCards{display:grid'])assert.ok(css.includes(s),s);
assert.ok(js.includes("if(open)sidebar.classList.remove('collapsed')"));
assert.ok(fs.readFileSync('POS.html','utf8').includes('20261226-16'));});
