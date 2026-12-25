import test from 'node:test'; import assert from 'node:assert'; import fs from 'node:fs';
const o=fs.readFileSync('Orders.html','utf8'), css=fs.readFileSync('assets/aquanic-ui.css','utf8');
test('orders compact icon buttons, abbreviated headers',()=>{
  for(const h of ['Order','Customer','Items','Amount','Status','Staff','Address','Jars']) assert.match(o,new RegExp('<th>'+h+'</th>'));
  assert.match(o,/aq-icon-btn[^>]*>₹</); assert.match(o,/aq-icon-btn[^>]*>✕</); assert.match(o,/aq-icon-btn[^>]*>✓</);
  const w=[...css.split('ORDERS COMPACT v10')[1].matchAll(/width:(\d+)%!important/g)].slice(0,8).map(m=>+m[1]);
  assert.equal(w.reduce((a,b)=>a+b,0),100);
});
