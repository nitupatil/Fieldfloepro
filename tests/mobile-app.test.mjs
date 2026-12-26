import test from 'node:test';import assert from 'node:assert';import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8'),js=fs.readFileSync('assets/aquanic-ui.js','utf8');
test('mobile app v14',()=>{assert.match(css,/MOBILE APP v14/);assert.match(css,/@media\(max-width:820px\)/);assert.match(css,/#aqBottomNav\{display:flex/);assert.match(js,/aq-appbar/);assert.match(js,/data-label|dataset.label/);assert.match(fs.readFileSync('Orders.html','utf8'),/20261226-20/)});
