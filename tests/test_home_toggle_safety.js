const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf("$('#tEn').addEventListener('change',"),end=html.indexOf('// 临时暂停：',start);assert(start>=0&&end>start);
const nodes={},messages=[],calls=[];let confirm=true,commandError=null,readError=null,readValue='1';
function $(id){return nodes[id]||(nodes[id]={checked:true,disabled:false,dataset:{},addEventListener(_type,fn){this.change=fn}})}
const c=vm.createContext({$,F:{auto:true},HOMEK:{},ask:async()=>confirm,paint:async()=>{},pillOn:()=>{},pillOff:()=>{},toast:(s,t)=>messages.push([s,t]),
 adb:{enable:async()=>{calls.push('enable');if(commandError)throw commandError;return ''},disable:async()=>{calls.push('disable');if(commandError)throw commandError;return ''},auto:async v=>{calls.push('auto '+v);if(commandError)throw commandError}},
 refresh:async()=>{calls.push('refresh');if(readError)throw readError;c.HOMEK={enabled:readValue,auto:readValue};for(const id of ['#tEn','#tAuto'])$(id).disabled=!!$(id).dataset.toggleLock}});
vm.runInContext(html.slice(start,end),c);
async function run(id,on=true){const t=$(id);delete t.dataset.toggleLock;t.checked=on;t.disabled=false;messages.length=0;calls.length=0;await t.change({target:t});return t}
(async()=>{
 for(const id of ['#tEn','#tAuto']){
  confirm=false;let t=await run(id);assert.equal(t.checked,false);assert.deepEqual(calls,[]);
  confirm=true;readValue='1';t=await run(id);assert.equal(t.disabled,false);assert.match(messages.at(-1)[0],/确认/);assert.equal(calls.at(-1),'refresh');
  for(const error of [new Error('exit 1'),new Error('timeout'),new Error('bridge')]){
    commandError=error;t=await run(id);assert.equal(t.disabled,false);
    assert.match(messages.at(-1)[0],/当前已是所需(?:状态|设置)/);assert.equal(calls.filter(x=>x!=='refresh').length,1);
  }commandError=null;
  readValue='0';t=await run(id);assert.equal(t.disabled,false);assert.match(messages.at(-1)[0],/这次没有改成/);assert.equal(t.checked,false,'开启失败时开关应弹回关闭');
  readValue='1';t=await run(id,false);assert.equal(t.disabled,false);assert.match(messages.at(-1)[0],/这次没有改成/);assert.equal(t.checked,true,'关闭失败时开关应弹回开启');
  readError=new Error('read failed');t=await run(id);assert.equal(t.disabled,true);assert.match(messages.at(-1)[0],/未确认/);readError=null;
  readValue='0';t=await run(id);assert.equal(t.disabled,false);assert.match(messages.at(-1)[0],/这次没有改成/);assert.equal(t.checked,false,'开启失败时开关应弹回关闭');
  readValue='0';t=await run(id,false);assert.equal(t.disabled,false);assert.match(messages.at(-1)[0],/确认/);
 }
 for(const id of ['#tEn','#tAuto']){
  const t=$(id);delete t.dataset.toggleLock;t.checked=true;let release;
  const original=id==='#tEn'?c.adb.enable:c.adb.auto;
  if(id==='#tEn')c.adb.enable=()=>new Promise(r=>{release=r});else c.adb.auto=()=>new Promise(r=>{release=r});
  readValue='1';const pending=t.change({target:t});await new Promise(setImmediate);
  assert.equal(typeof release,'function');await c.refresh();assert.equal(t.disabled,true);
  release('');await pending;assert.equal(t.disabled,false);assert.equal(t.dataset.toggleLock,undefined);
  if(id==='#tEn')c.adb.enable=original;else c.adb.auto=original;
 }
 const line=html.match(/auto:async v=>\{const r=await execR\(`\$\{SH\} auto \$\{v\}`\);if\(r.code\)throw new Error\([^\n]+/);assert(line,'auto must check exit code');
 console.log('home toggle safety: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
