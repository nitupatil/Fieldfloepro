import test from 'node:test';import assert from 'node:assert';import fs from 'node:fs';
const css=fs.readFileSync(new URL('../assets/aquanic-ui.css',import.meta.url),'utf8');
const orders=fs.readFileSync(new URL('../Orders.html',import.meta.url),'utf8');
test('v30 register dense layer',()=>{assert.match(css,/v30 ORDER REGISTER DENSE/);assert.match(css,/\.orders-panel-header\{display:none/);assert.match(css,/\.erp-shortcut-bar\{display:none/);assert.match(orders,/data-view/);assert.match(orders,/Live order register/);});
