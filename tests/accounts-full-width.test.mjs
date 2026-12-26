import test from 'node:test'; import assert from 'node:assert/strict'; import fs from 'node:fs';
const css=fs.readFileSync(new URL('../assets/aquanic-ui.css',import.meta.url),'utf8');
const acc=fs.readFileSync(new URL('../Accounts.html',import.meta.url),'utf8');
test('Accounts scoped + screen pinned to rail, no 264px offset',()=>{
 assert.match(acc,/aq-shell aq-accounts/);
 assert.match(css,/ACCOUNTS FULL WIDTH v11/);
 assert.match(css,/body\.aq-accounts \.screen\{left:68px!important;right:0!important/);
 assert.match(css,/body\.aq-accounts \.screenbody\{[^}]*padding:0!important/);
 assert.match(css,/body\.aq-accounts \.panel table[^{]*\{[^}]*min-width:0!important;table-layout:fixed!important/);
 assert.match(acc,/aquanic-ui\.css\?v=20261226-22/);
});
test('collapsed rail baked in + summary full width',()=>{
 for(const f of ['Orders.html','Accounts.html','Dashboard.html','Customers.html']){
  const h=fs.readFileSync(new URL('../'+f,import.meta.url),'utf8');
  assert.match(h,/<aside class="sidebar[^"]*collapsed"/,f);
 }
 assert.match(css,/Collapsed rail from first paint/);
 assert.match(css,/\.order-kpis[^{]*\{width:100%!important/);
});
