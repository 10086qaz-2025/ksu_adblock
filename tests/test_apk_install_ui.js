const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf("$('#apkInstall')&&"),b=html.indexOf('// 显示状态始终以系统实际状态为准。',a);
assert(a>=0&&b>a);
async function scenario(install,sync,hide){
  const button={},calls=[],messages=[];let refreshed=0;
  const c=vm.createContext({$:()=>button,APK:'apk',busy:async (_,fn)=>fn(),
    execR:async cmd=>{calls.push(cmd);const r=cmd.endsWith(' install')?install:cmd.endsWith(' sync')?sync:hide;if(r instanceof Error)throw r;return r},
    toast:(text,tone)=>messages.push({text,tone}),apkRefresh:async()=>{refreshed++}});
  vm.runInContext(html.slice(a,b),c);await button.onclick({currentTarget:button});
  assert.equal(refreshed,1);return {calls,messages};
}
(async()=>{
  for(const out of ['installed','already']){
    const result=await scenario({code:0,out},{code:0},{code:0,out:'hidden'});
    assert.deepEqual(result.calls,['apk install','apk sync','apk hide-launcher']);
    assert(!result.messages[0].text.includes('隐藏未确认'));
  }
  for(const hide of [{code:1,out:'fail'}, {code:0,out:'unknown'},new Error('lost')]){
    const result=await scenario({code:0,out:'installed'},{code:0},hide);
    assert.equal(result.messages[0].text,'组件已安装，桌面图标隐藏未确认');
  }
  const badSync=await scenario({code:0,out:'installed'},{code:1},null);
  assert(!badSync.calls.includes('apk hide-launcher'));
  assert(badSync.messages[0].text.includes('规则同步失败'));
  const badInstall=await scenario({code:1,out:'INSTALL_FAILED'},null,null);
  assert.deepEqual(badInstall.calls,['apk install']);assert(badInstall.messages[0].text.includes('安装失败'));
  console.log('安装后隐藏桌面入口及错误提示: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
