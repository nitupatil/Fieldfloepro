import test from 'node:test'; import assert from 'node:assert/strict'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8');
test('expanded nav-link not capped at 54px, labels visible',()=>{
 assert.match(css,/aq-erp-v18 \.sidebar \.nav-link\{[^}]*min-width:0!important;max-width:none!important/s);
 assert.match(css,/not\(\.aq-side-collapsed\) \.sidebar \.nav-text\{display:block!important;visibility:visible!important;opacity:1!important/s);
});
test('brand/tagline not capped at 54px',()=>{
 assert.match(css,/aq-erp-v18 \.sidebar \.aq-brand\{width:100%!important;min-width:0!important;max-width:none!important/s);
 assert.match(css,/\.aq-brand-sub\{display:block!important;visibility:visible!important;opacity:1!important;width:100%!important/s);
});
test('search dropdown not clipped by main scroller',()=>{
 assert.match(css,/\.main>\.aq-erp-topbar[^{]*\{flex:0 0 54px!important;overflow:visible!important/s);
 assert.match(css,/\.aq-erp-results\.open\{display:block!important\}/);
});
