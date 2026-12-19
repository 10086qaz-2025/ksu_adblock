const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('// 开关只引导用户进入系统设置'),end=html.indexOf("$('#apkUninstall')",start);
assert(start>=0&&end>start);

async function scenario({want,conflict=false,confirm=true,code=0,throws=false}){
  const events={},calls=[],messages=[],prompts=[];
  const toggle={checked:want,addEventListener:(type,fn)=>events.change=fn};
  let refreshes=0;
  const ctx=vm.createContext({$:()=>toggle,APK:'apk',
    document:{visibilityState:'visible',addEventListener:(type,fn)=>events[type]=fn},
    window:{addEventListener:(type,fn)=>events[type]=fn},
    exec:async cmd=>(calls.push(cmd),conflict?'conflict=1':''),
    kv:s=>({conflict:s?'1':'0'}),ask:async s=>(prompts.push(s),confirm),
    execR:async cmd=>{calls.push(cmd);if(throws)throw Error('failed');return {code}},
    toast:s=>messages.push(s),apkRefresh:async()=>{refreshes++}});
  vm.runInContext(html.slice(start,end),ctx);
  await events.change({target:toggle});
  assert.equal(toggle.checked,!want,'恢复实际状态，不预报成功');
  assert(!calls.some(s=>/apk (enable|disable)$/.test(s)));
  if(want)assert(prompts[0].includes('读取屏幕上的文字'));
  if(conflict)assert(prompts[0].includes('同类无障碍应用'));
  if(!confirm&&want){assert(!calls.includes('apk open-settings'));return}
  assert(calls.includes('apk open-settings'));
  if(code||throws){assert(messages.some(s=>s.includes('无法启动')));events.focus();assert.equal(refreshes,0)}
  else{assert(!messages.some(s=>/已开启|已关闭|设置已打开/.test(s)));events.focus();assert.equal(refreshes,1);events.visibilitychange();assert.equal(refreshes,1)}
}
(async()=>{
  await scenario({want:true,conflict:true});
  await scenario({want:true,confirm:false});
  await scenario({want:false});
  await scenario({want:true,code:1});
  await scenario({want:false,throws:true});
  console.log('无障碍设置引导与返回刷新: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
