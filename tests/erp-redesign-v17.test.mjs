import{test}from'node:test';import assert from'node:assert';import{readFileSync}from'node:fs';
const css=readFileSync(new URL('../assets/aquanic-ui.css',import.meta.url),'utf8');
test('v17 design system',()=>{for(const s of['ERP REDESIGN v17','--aq-navy','max-width:1199px','max-width:767px','prefers-reduced-motion',':focus-visible'])assert(css.includes(s),s)});
