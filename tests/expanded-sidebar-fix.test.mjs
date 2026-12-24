import test from 'node:test'; import assert from 'node:assert/strict'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8'), js=fs.readFileSync('assets/aquanic-ui.js','utf8');
test('sidebar top fully visible, nav scrolls',()=>{assert.match(css,/\.sidebar\{[^}]*height:100dvh!important[^}]*padding-top:14px!important[^}]*overflow-y:auto!important/s);assert.match(css,/\.aq-brand\{flex:0 0 auto!important/);assert.match(js,/if \(!collapsed\) railSidebar\.scrollTop = 0/);});
test('orders table min widths + inner h-scroll',()=>{assert.match(css,/\.orders-table\{min-width:1180px!important/);assert.match(css,/\.table-scroll\{overflow-x:auto!important/);assert.match(css,/\.cell-select\{min-width:118px!important/);});
