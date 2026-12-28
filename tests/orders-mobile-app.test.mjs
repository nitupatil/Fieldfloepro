import {test} from 'node:test';import assert from 'node:assert';import {readFileSync} from 'node:fs';
const o=readFileSync('Orders.html','utf8');
test('mobile app polish is <=767px only',()=>{
 const i=o.indexOf('mobile app (APK) polish');assert.ok(i>0);
 assert.ok(o.slice(i,i+140).includes('@media(max-width:767px)'));
 assert.ok(o.includes('m-order-card')&&o.includes('m-pill')&&o.includes('erp-nav svg'));
 assert.ok(o.includes('env(safe-area-inset-bottom)'));
});
