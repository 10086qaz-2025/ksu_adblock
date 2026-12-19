const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('async function loadSplash()'),end=html.indexOf('// 下拉统一行为',start);
// The direct delegated handler must be the sole handler incrementing the list.
assert(start>=0);
const section=html.slice(start,end>start?end:html.length);
assert.equal((section.match(/SPL_SHOW\s*\+=\s*16/g)||[]).length,1,'每次点击只增加一页');
assert.match(section,/\$\('#splist'\)\.addEventListener\('click'/);
console.log('splash show more: OK');
