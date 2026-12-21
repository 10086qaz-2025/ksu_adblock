const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('// 显示状态始终以系统实际状态为准。'),end=html.indexOf("$('#apkUninstall')",start);
assert(start>=0&&end>start);
async function returnsFromSystem(){
  const events={},tab={classList:{contains:()=>true}},toggle={addEventListener(){}};let refresh=0;
  const document={visibilityState:'visible',addEventListener:(name,fn)=>events[name]=fn};
  const ctx=vm.createContext({$:s=>s==='#tab-apps'?tab:toggle,document,window:{addEventListener:(name,fn)=>events[name]=fn},
    clearTimeout:()=>{},setTimeout:fn=>{fn();return 1},apkRefresh:async()=>{refresh++}});
  vm.runInContext(html.slice(start,end),ctx);
  events.focus();await Promise.resolve();assert.equal(refresh,1,'手动返回模块需刷新服务状态');
  document.visibilityState='hidden';events.visibilitychange();assert.equal(refresh,1,'后台不应刷新');
}
(async()=>{assert(!html.includes('id="apkToggle"'),'do not reintroduce a second direct authorization toggle');await returnsFromSystem();console.log('accessibility settings return: OK')})().catch(e=>{console.error(e);process.exitCode=1});
