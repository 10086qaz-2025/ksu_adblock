const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
assert.match(html,/无障碍服务名称：净网 · 开屏跳过/);
assert.match(html,/开屏跳过总开关/);
assert.match(html,/一键修复/);
assert(!html.includes('id="apkToggle"'), '无障碍不再有独立开关，统一由开屏总开关控制');
assert.match(html,/id="apkSettings">系统无障碍设置/);
const start=html.indexOf('let apkSettingsOpening'),end=html.indexOf("$('#apkUninstall')&&",start);
assert(start>=0&&end>start);
const button={},calls=[],messages=[];
let result={code:0,out:'opened\n'};
const ctx=vm.createContext({$:(s)=>s==='#apkSettings'?button:null,APK:'apk',
  busy:(_,fn)=>fn(),document:{visibilityState:'visible',addEventListener(){}},window:{addEventListener(){}},
  execR:async command=>{calls.push(command);return result;},toast:(text,kind)=>messages.push([text,kind])});
vm.runInContext(html.slice(start,end),ctx);
(async()=>{
  await button.onclick({currentTarget:button});
  assert.deepEqual(calls,['apk open-settings']);
  assert.equal(messages.length,0);
  result={code:1,out:'fail:open-settings'};
  await button.onclick({currentTarget:button});
  assert.deepEqual(calls,['apk open-settings','apk open-settings']);
  assert.match(messages.at(-1)[0],/手动进入系统设置/);
  console.log('无障碍入口与系统服务名称: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
