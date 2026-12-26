import test from 'node:test'; import assert from 'node:assert'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8'), js=fs.readFileSync('assets/aquanic-ui.js','utf8');
test('mobile clean v15 phone only',()=>{
 assert.match(css,/MOBILE CLEAN v15/); assert.match(css,/@media\(max-width:820px\)\{[^]*\.aq-mobile-search/);
 assert.match(css,/\.aq-tab-ico/); assert.match(js,/aq-mobile-search/); assert.match(js,/aq-tab-ico/);
 assert.match(fs.readFileSync('Orders.html','utf8'),/20261226-20/);
});
