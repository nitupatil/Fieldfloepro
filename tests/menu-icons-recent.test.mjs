import test from 'node:test'; import assert from 'node:assert'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8'), js=fs.readFileSync('assets/aquanic-ui.js','utf8');
test('no jerky menu transition',()=>{assert.match(css,/@view-transition\{navigation:none\}/);assert.match(css,/\.sidebar \*,[\s\S]*transition:none!important/)});
test('constant colorful icons',()=>{for(const k of ['dashboard','orders','pos','customers','map','inventory','accounts','reorder','whatsapp','calendar','employeesetup','coupons','reports','settings'])assert.ok(js.includes(k+':['),k);assert.match(css,/\.aq-nav-ico\{width:38px;height:38px/)});
test('recent popup not page',()=>{assert.match(js,/aq-recent-overlay/);assert.match(js,/recentBtn\.textContent = '🕘 Recent'/);assert.match(js,/appendChild\(recentSection\)/)});
test('cache v7',()=>{assert.match(fs.readFileSync('Orders.html','utf8'),/20261226-22/);assert.doesNotMatch(fs.readFileSync('Orders.html','utf8'),/20261226-6/)});
test('icon not hidden by span rule + popup click inline',()=>{assert.match(js,/<i class="aq-nav-ico"/);assert.match(css,/\.nav-link \.aq-nav-ico\{display:grid!important/);assert.match(js,/recentOverlay\.style\.display = 'flex'/);assert.match(js,/recentBtn\.onclick = openRecent/)});
test('recent overlay var not clobbered by drawer overlay',()=>{
  assert.doesNotMatch(js,/var overlay\b/);
  assert.match(js,/var recentOverlay = document\.createElement/);
  assert.match(js,/var drawerOverlay = document\.getElementById/);
});
test('icons baked into HTML for first paint (no JS pop-in)',()=>{
  for(const p of ['Accounts','Calendar','Coupons','Customers','Dashboard','EmployeeSetup','Inventory','Map','Orders','POS','Reorder','Reports','Settings','WhatsApp']){
    const html=fs.readFileSync(p+'.html','utf8');
    const baked=(html.match(/class="aq-nav-ico"/g)||[]).length;
    assert.equal(baked,14,p+' baked icons');
    assert.match(html,/20261226-22/,p+' cache');
  }
  // JS must not replace baked icons (would reflow/pop)
  assert.match(js,/if \(a\.querySelector\('\.aq-nav-ico'\)\)/);
});
