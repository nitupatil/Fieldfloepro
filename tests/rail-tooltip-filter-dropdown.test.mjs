import test from 'node:test';import assert from 'node:assert/strict';import fs from 'node:fs';
const read=f=>fs.readFileSync(new URL('../'+f,import.meta.url),'utf8');
const css=read('assets/aquanic-ui.css'),js=read('assets/aquanic-ui.js');
test('rail hover shows name tooltip only, menu does not expand on hover',()=>{
 assert.ok(!css.includes('.sidebar.collapsed:hover'));
 assert.match(css,/\.aq-rail-tip\{/);assert.match(css,/\.aq-rail-tip\.show\{opacity:1\}/);
 assert.ok(js.includes("railTip.className = 'aq-rail-tip'"));
 assert.ok(js.includes("brand.dataset.aqTip = 'Aquanic'"));
 assert.ok(js.includes("a.dataset.aqTip = name"));
 assert.ok(js.includes("railSidebar.classList.contains('collapsed')"));
});
test('expand only via pin button, preference saved',()=>{
 assert.ok(js.includes("toggle.addEventListener('click'"));
 assert.ok(js.includes("localStorage.setItem('aqSidebar'"));
 assert.ok(js.includes("toggle.dataset.aqTip = c ? 'Expand menu' : 'Collapse menu'"));
});
test('column filter is dropdown All + unique sorted values, blank, limit',()=>{
 assert.ok(js.includes("document.createElement('select')"));
 assert.ok(js.includes("all.textContent = 'All'"));
 assert.ok(js.includes('populateColFilters'));
 assert.ok(js.includes('localeCompare'));
 assert.ok(js.includes('values.slice(0, 100)'));
 assert.ok(js.includes("blank.textContent = '(Blank)'"));
 assert.ok(!js.includes("input.placeholder = 'Filter'"));
});
test('dropdown selection exact-filters, clear resets, selection preserved',()=>{
 assert.ok(js.includes('text === v'));
 assert.ok(js.includes("select.addEventListener('change'"));
 assert.ok(js.includes('var current = sel.value'));
 assert.ok(js.includes('sel.value = current'));
 assert.ok(js.includes("i.value = ''"));
 assert.match(css,/select\.aq-col-filter/);
});
test('asset version 19',()=>{assert.ok(read('Orders.html').includes('aquanic-ui.css?v=20261224-20'));assert.ok(read('Orders.html').includes('aquanic-ui.js?v=20261224-20'))});
