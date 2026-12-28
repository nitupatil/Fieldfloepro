import {test} from 'node:test';import assert from 'node:assert';import {readFileSync} from 'node:fs';
const o=readFileSync('Orders.html','utf8');
test('mobile app polish is <=767px only',()=>{
 const i=o.indexOf('mobile app (APK) polish');assert.ok(i>0);
 assert.ok(o.slice(i,i+140).includes('@media(max-width:767px)'));
 assert.ok(o.includes('m-order-card')&&o.includes('m-pill')&&o.includes('erp-nav svg'));
 assert.ok(o.includes('env(safe-area-inset-bottom)'));
});
test('mobile order cards sharp corners minimal side gap',()=>{
 assert.ok(o.includes('.mobile-cards{gap:6px!important;padding:2px 3px'));
 assert.ok(o.includes('.m-order-card{padding:12px!important;border:1px solid #b6c2d4!important;border-radius:0!important'));
});
