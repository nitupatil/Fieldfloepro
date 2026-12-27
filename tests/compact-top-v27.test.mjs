import test from 'node:test'; import assert from 'node:assert/strict';
import {readFileSync,readdirSync} from 'node:fs';
const css=readFileSync('assets/aquanic-ui.css','utf8');
test('v27 compact top + menu',()=>{
 assert.match(css,/v27 ULTRA-COMPACT/);
 assert.match(css,/\.sidebar\{overflow-y:hidden/);
 assert.match(css,/nav-link\{[^}]*max-height:38px/);
 assert.match(css,/\.kpi,[^}]*min-height:38px/);
 const html=readdirSync('.').filter(f=>f.endsWith('.html'));
 for(const f of html){const s=readFileSync(f,'utf8'); if(s.includes('aquanic-ui.css')) assert.ok(s.includes('20261227-27'),f);}
});
