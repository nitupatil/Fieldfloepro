import test from 'node:test'; import assert from 'node:assert/strict'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8');
const v22=css.slice(css.indexOf('v22 COMPLETE REDESIGN AUDIT FIXES'));
test('v22 tablet 768-820 is a tablet shell, not mobile hybrid',()=>{
 assert.ok(v22.length>0,'v22 block present');
 assert.match(v22,/@media\(min-width:768px\) and \(max-width:820px\)/);
 assert.match(v22,/\.sidebar\{display:flex!important;position:fixed!important/);
 assert.match(v22,/#aqBottomNav,html body\.aq-shell \.aq-appbar\{display:none!important\}/);
 assert.match(v22,/table\{display:table!important/);
 assert.match(v22,/thead\{display:table-header-group!important\}/);
 assert.match(v22,/tbody td::before\{content:none!important\}/);
 assert.match(v22,/\.product-grid\{grid-template-columns:repeat\(3,minmax\(0,1fr\)\)!important\}/);
});
test('v22 mobile More sheet tiles fill column, labels wrap at words',()=>{
 assert.match(v22,/@media\(max-width:767px\)\{[^}]*\.sidebar\.mobile-open \.nav-link/);
 assert.match(v22,/\.nav-link[^{]*\{width:100%!important;min-width:0!important;max-width:none!important/);
 assert.match(v22,/overflow-wrap:normal!important;word-break:normal!important/);
});
test('v22 inventory summary sub-label and tablet row actions fit',()=>{
 assert.match(v22,/#summaryCards>\.card span\{[^}]*text-overflow:ellipsis!important/);
 assert.match(v22,/table td \.btn[^{]*\{max-width:100%!important;white-space:normal!important/);
 assert.match(v22,/\.admin-delivery-filters\{margin:0 0 12px!important/);
});
test('v22 cache version on every page',()=>{
 for(const f of fs.readdirSync('.').filter(x=>x.endsWith('.html')).concat(['shop/index.html'])){
  const t=fs.readFileSync(f,'utf8');
  if(t.includes('aquanic-ui.css')) assert.ok(t.includes('aquanic-ui.css?v=20261226-22'),f);
  if(t.includes('aquanic-ui.js')) assert.ok(t.includes('aquanic-ui.js?v=20261226-22'),f);
 }
});
