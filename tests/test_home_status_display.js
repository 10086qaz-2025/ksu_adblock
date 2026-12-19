const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('function homeStatusDisplay('),b=html.indexOf('async function refresh()',a);assert(a>=0&&b>a);
const c=vm.createContext({});vm.runInContext(html.slice(a,b),c);
const normal={enabled:'1',paused:'0',suspended:'0',mounted:'1',live:'100',hosts_match:'1'};
assert.equal(c.homeStatusDisplay(normal).active,true);
for(const key of ['paused','suspended']){const r=c.homeStatusDisplay({...normal,[key]:'1'});assert.equal(r.active,false);assert.match(r.label,/暂停/)}
const closed=c.homeStatusDisplay({...normal,enabled:'0'});assert.equal(closed.active,false);assert.match(closed.label,/待确认/);
const stale=c.homeStatusDisplay({...normal,hosts_match:'0'});assert.equal(stale.active,false);assert.match(stale.label,/不一致/);
assert.equal(c.homeStatusDisplay({...normal,enabled:'unknown'}).label,'状态待确认');
console.log('home status display: OK');
