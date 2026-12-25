import test from 'node:test'; import assert from 'node:assert'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8');
test('no right white space: content cap removed, table full width',()=>{
  assert.match(css,/FULL WIDTH v8/);
  assert.match(css,/\.content,html body\.aq-shell \.order-content,[\s\S]*?max-width:none!important/);
  assert.match(css,/\.main,html body\.aq-shell \.main-wrap\{\s*\n width:calc\(100% - 68px\)!important/);
  assert.match(css,/html body\.aq-shell table,html body\.aq-transitions table\{width:100%!important\}/);
  // the capped pages really do carry the cap this overrides
  for(const p of ['Accounts','Calendar','WhatsApp','Delivery'])
    assert.match(fs.readFileSync(p+'.html','utf8'),/\.content\{[^}]*max-width:(1400|1600|1700)px/,p);
});
test('cache v8 everywhere',()=>{
  for(const p of ['Orders','Accounts','Calendar','WhatsApp','Delivery','Dashboard','Customers'])
    assert.match(fs.readFileSync(p+'.html','utf8'),/20261226-10/,p);
});
