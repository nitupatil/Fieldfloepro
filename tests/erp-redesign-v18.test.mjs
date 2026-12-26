import test from 'node:test'; import assert from 'node:assert'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8'), js=fs.readFileSync('assets/aquanic-ui.js','utf8');
test('v18 desktop labeled collapsible sidebar + top header',()=>{
 assert.match(css,/ERP REDESIGN v18/); assert.match(css,/--aq-side:232px/);
 assert.match(css,/aq-side-collapsed/); assert.match(js,/aq-erp-topbar/);
 assert.match(js,/aq-erp-crumb/); assert.match(js,/Search modules/);
 assert.match(js,/aqSidebarCollapsed/); assert.match(css,/@media\(min-width:768px\) and \(max-width:1199px\)/);
 assert.match(css,/@media\(max-width:767px\)/);
});
test('cache v18 all shell pages',()=>{
 for(const f of fs.readdirSync('.').filter(f=>f.endsWith('.html'))){
  const t=fs.readFileSync(f,'utf8'); if(t.includes('aquanic-ui.css')) assert.ok(t.includes('20261226-23'),f);
 }
});
