const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function installAndSyncSkip('),b=html.indexOf('// 显示状态始终以系统实际状态为准。',a);
assert(a>=0&&b>a);
async function scenario(install,sync,hide){
  const buttons={},calls=[],messages=[];const refreshed=[];const $=id=>buttons[id]||(buttons[id]={});
  const c=vm.createContext({$,APK:'apk',busy:async (_,fn)=>fn(),
    execR:async cmd=>{calls.push(cmd);const r=cmd.endsWith(' install')?install:cmd.endsWith(' sync')?sync:hide;if(r instanceof Error)throw r;return r},
    toast:(text,tone)=>messages.push({text,tone}),skipControlStatus:async()=>{refreshed.push('policy')},apkRefresh:async()=>{refreshed.push('package')}});
  vm.runInContext(html.slice(a,b),c);await $('#apkInstall').onclick({currentTarget:$('#apkInstall')});
  assert.deepEqual(refreshed,['policy','package']);return {calls,messages};
}
(async()=>{
  for(const out of ['installed','already']){
    const result=await scenario({code:0,out},{code:0,out:'synced'},{code:0,out:'hidden'});
    assert.deepEqual(result.calls,['apk install','apk sync','apk hide-launcher']);
    assert(!result.messages[0].text.includes('隐藏未确认'));
  }
  for(const hide of [{code:1,out:'fail'}, {code:0,out:'unknown'},new Error('lost')]){
    const result=await scenario({code:0,out:'installed'},{code:0,out:'synced'},hide);
    assert.equal(result.messages[0].text,'组件已安装，桌面图标隐藏未确认');
  }
  const badSync=await scenario({code:0,out:'installed'},{code:1},null);
  assert(!badSync.calls.includes('apk hide-launcher'));
  assert(badSync.messages[0].text.includes('规则同步失败'));
  const badInstall=await scenario({code:1,out:'INSTALL_FAILED'},null,null);
  assert.deepEqual(badInstall.calls,['apk install']);assert(badInstall.messages[0].text.includes('安装失败'));
  for(const mode of ['good','cancel','not-eligible','bad-install','bad-sync','unknown-after-install']){
    const buttons={},calls=[],messages=[];let advances=0,asked=0,status=0;
    const $=id=>buttons[id]||(buttons[id]={hidden:true});
    const c=vm.createContext({$,APK:'apk',busy:async(_,f)=>f(),
      ask:async()=>{asked++;return mode!=='cancel'},toast:s=>messages.push(s),
      skipControlStatus:async()=>{++status;$('#skipQuickStart').hidden=status!==1||mode==='not-eligible';
        $('#skipSetupOn').hidden=true;return status===1||mode==='unknown-after-install'?'unknown':'off';},
      apkRefresh:async()=>{},applySkipControl:async action=>{assert.equal(action,'enable');advances++},
      execR:async cmd=>{calls.push(cmd);if(cmd.endsWith(' install'))return {code:mode==='bad-install'?1:0,out:'installed'};
        if(cmd.endsWith(' sync'))return {code:0,out:mode==='bad-sync'?'':'synced'};return {code:0,out:'hidden'}}});
    vm.runInContext(html.slice(a,b),c);
    await $('#bSkipAll').onclick({currentTarget:$('#bSkipAll')});
    assert.equal(asked,mode==='not-eligible'?0:1,mode);
    assert.equal(advances,mode==='good'?1:0,mode);
    if(mode==='cancel'||mode==='not-eligible')assert.equal(calls.length,0,mode);
    if(mode==='bad-sync')assert.deepEqual(calls,['apk install','apk sync']);
    if(mode==='good')assert.deepEqual(calls,['apk install','apk sync','apk hide-launcher']);
  }
  console.log('安装后隐藏桌面入口及错误提示: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
