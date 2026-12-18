const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf("$('#apkInstall')&&"),end=html.indexOf('// 无障碍开关',start);
assert(start>=0&&end>start);
const button={},calls=[],notes=[];let install,sync;
const ctx=vm.createContext({$:()=>button,APK:'APK',busy:(_b,f)=>f(),apkRefresh:async()=>{},
  toast:(text,tone)=>notes.push([text,tone]),execR:async cmd=>{
    calls.push(cmd);return cmd==='APK install'?install:sync;
  }});
vm.runInContext(html.slice(start,end),ctx);
(async()=>{
  install={code:1,out:'fail:signature-incompatible'};sync={code:0,out:''};
  await button.onclick({currentTarget:button});
  assert.deepEqual(calls,['APK install']);assert.match(notes.at(-1)[0],/旧组件已保留/);
  calls.length=0;notes.length=0;install={code:0,out:'installed'};sync={code:1,out:'sync-fail'};
  await button.onclick({currentTarget:button});
  assert.deepEqual(calls,['APK install','APK sync']);assert.match(notes.at(-1)[0],/同步失败/);
  console.log('组件安装失败与同步状态提示: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
