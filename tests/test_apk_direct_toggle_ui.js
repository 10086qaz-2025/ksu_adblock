const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('// 显示状态始终以系统实际状态为准。'),end=html.indexOf("$('#apkUninstall')",start);
assert(start>=0&&end>start);
async function scenario(want,confirm,fail=false){
  const events={},calls=[],prompts=[],messages=[];let refresh=0;
  const toggle={checked:want,addEventListener:(type,fn)=>events.change=fn};
  const ctx=vm.createContext({$:()=>toggle,APK:'apk',document:{addEventListener(){}},window:{addEventListener(){}},
    kv:()=>({conflict:'1'}),ask:async s=>(prompts.push(s),confirm),
    execR:async cmd=>{calls.push(cmd);if(cmd.endsWith(' detect'))return {code:0,out:'conflict=1'};return {code:fail?1:0,out:want?'enabled':'disabled'}},
    toast:s=>messages.push(s),apkRefresh:async()=>{refresh++}});
  vm.runInContext(html.slice(start,end),ctx);await events.change({target:toggle});
  assert(prompts[0].includes('修改系统无障碍授权'));assert(prompts[0].includes('读取界面并代为点击'));
  if(want)assert(prompts[0].includes('其他已启用的无障碍服务或已安装 GKD'));
  assert.equal(calls.includes('apk '+(want?'enable':'disable')),confirm);
  assert.equal(refresh,1);if(fail&&confirm)assert(messages.some(s=>s.includes('净网 · 开屏跳过')));
}
async function returnsFromSystem(){
  const events={},tab={classList:{contains:()=>true}},toggle={addEventListener(){}};let refresh=0;
  const document={visibilityState:'visible',addEventListener:(name,fn)=>events[name]=fn};
  const ctx=vm.createContext({$:s=>s==='#tab-apps'?tab:toggle,document,window:{addEventListener:(name,fn)=>events[name]=fn},
    clearTimeout:()=>{},setTimeout:fn=>{fn();return 1},apkRefresh:async()=>{refresh++}});
  vm.runInContext(html.slice(start,end),ctx);
  events.focus();await Promise.resolve();assert.equal(refresh,1,'手动返回模块需刷新服务状态');
  document.visibilityState='hidden';events.visibilitychange();assert.equal(refresh,1,'后台不应刷新');
}
(async()=>{for(const want of [true,false])for(const confirm of [true,false])await scenario(want,confirm);await scenario(true,true,true);await returnsFromSystem();console.log('direct toggle UI: OK')})().catch(e=>{console.error(e);process.exitCode=1});
