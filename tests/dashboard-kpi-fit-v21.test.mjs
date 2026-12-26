import test from 'node:test'; import assert from 'node:assert/strict'; import fs from 'node:fs';
const css=fs.readFileSync('assets/aquanic-ui.css','utf8');
test('v21 KPI strip fits expanded desktop, no h-scroll',()=>{
 const v21=css.slice(css.indexOf('v21 DASHBOARD KPI STRIP FIT'));
 assert.ok(v21.length>0,'v21 block present');
 assert.match(v21,/@media\(min-width:1200px\)/);
 assert.match(v21,/aq-erp-v18:not\(\.aq-accounts\):has\(\.sidebar\) \.kpis,/);
 assert.match(v21,/display:grid!important;grid-auto-flow:column!important;/);
 assert.match(v21,/grid-auto-columns:minmax\(0,1fr\)!important/);
 assert.match(v21,/overflow-x:hidden!important/);
 assert.match(v21,/\.kpis>\.kpi,[\s\S]*?flex-direction:column!important/);
 assert.match(v21,/\.kpi \.kpi-label,[\s\S]*?text-overflow:ellipsis!important/);
 assert.match(fs.readFileSync('Dashboard.html','utf8'),/aquanic-ui\.css\?v=20261226-24/);
 assert.equal((fs.readFileSync('Dashboard.html','utf8').match(/class="kpi"/g)||[]).length,8);
});
