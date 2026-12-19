const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path'),vm=require('node:vm'),cp=require('node:child_process');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'list-ui-'));
const data=path.join(tmp,'data'),bin=path.join(tmp,'bin');fs.mkdirSync(data);fs.mkdirSync(bin);
const target=path.join(data,'blacklist.txt');
const nodes={'#wl':{value:''},'#bl':{value:''}},messages=[],calls=[];
let mode='ok',confirm=true,readFail=false;
const c=vm.createContext({window:{__listsLoaded:true,__tabHooks:{}},DATA:data,SH:'fake-adblock',
  $:s=>nodes[s],b64:s=>Buffer.from(s).toString('base64'),busy:async(_,fn)=>fn(),ask:async()=>confirm,
  toast:s=>messages.push(s),refresh:async()=>{},exec:()=>{throw Error('unexpected exec')},
  execR:async cmd=>{calls.push(cmd);
    if(cmd.startsWith('cat ')){if(readFail)return {code:1,out:''};return {code:0,out:fs.readFileSync(cmd.slice(4),'utf8')}}
    if(cmd.startsWith('umask')){if(mode==='timeoutSave')throw Error('timeout');const r=cp.spawnSync('sh',['-c',cmd],{env:{...process.env,PATH:bin+':'+process.env.PATH},encoding:'utf8'});return {code:r.status,out:r.stdout}}
    if(cmd.includes('wl_save')){if(mode==='timeout')throw Error('timeout');return {code:mode==='fail'?1:0,out:mode==='deferred'?'apply-deferred\nRules: 10':'Rules: 10'}}
    if(cmd.endsWith(' rebuild')){if(mode==='timeout')throw Error('timeout');return {code:mode==='fail'?1:0,out:mode==='deferred'?'apply-deferred\nRules: 10':'Rules: 10'}}
    throw Error(cmd);
  }});
const adbStart=html.indexOf('const adb={'),adbEnd=html.indexOf('\n};',adbStart)+3;
vm.runInContext(html.slice(adbStart,adbEnd)+'\nwindow.adb=adb;',c);
const saveStart=html.indexOf('async function saveList('),saveEnd=html.indexOf("\n$('#src').addEventListener",saveStart);
vm.runInContext(html.slice(saveStart,saveEnd),c);
const hookStart=html.indexOf('  window.__tabHooks.lists=()=>{'),hookEnd=html.indexOf('\n  // 启动时恢复',hookStart);
vm.runInContext(html.slice(hookStart,hookEnd),c);
const tick=()=>new Promise(resolve=>setImmediate(resolve));
(async()=>{try{
  fs.writeFileSync(path.join(data,'whitelist.txt'),'# comment\n\nexample.org\n');fs.writeFileSync(target,'old\n');
  assert.equal(await c.window.adb.get('wl'),'# comment\n\nexample.org\n');
  readFail=true;await assert.rejects(c.window.adb.get('wl'));c.window.__listsLoaded=false;c.window.__tabHooks.lists();await tick();assert.equal(c.window.__listsLoaded,false);assert.match(messages.at(-1),/加载失败/);
  readFail=false;nodes['#wl'].value='pre-edit';c.window.__tabHooks.lists();await tick();assert.equal(c.window.__listsLoaded,false);assert.equal(nodes['#wl'].value,'pre-edit');assert.match(messages.at(-1),/加载前已有输入/);
  nodes['#wl'].value='';calls.length=0;c.window.__tabHooks.lists();c.window.__tabHooks.lists();await tick();assert.equal(c.window.__listsLoaded,true);assert.equal(calls.filter(x=>x.startsWith('cat ')).length,2);assert.equal(nodes['#wl'].value,'# comment\n\nexample.org\n');
  nodes['#bl'].value='new\n';fs.writeFileSync(path.join(bin,'base64'),'#!/bin/sh\nprintf partial\nexit 1\n',{mode:0o755});calls.length=0;await c.saveList('bl','#bl',{});assert.equal(fs.readFileSync(target,'utf8'),'old\n');assert(!calls.some(x=>x.endsWith(' rebuild')));assert.match(messages.at(-1),/保存失败/);
  fs.unlinkSync(path.join(bin,'base64'));calls.length=0;await c.saveList('bl','#bl',{});assert.equal(fs.readFileSync(target,'utf8'),'new\n');assert(calls.some(x=>x.endsWith(' rebuild')));assert.match(messages.at(-1),/DNS 状态请核查/);
  mode='fail';await c.saveList('bl','#bl',{});assert.match(messages.at(-1),/已保存.*未确认/);
  mode='deferred';await c.saveList('bl','#bl',{});assert.match(messages.at(-1),/延后/);
  mode='timeout';await c.saveList('bl','#bl',{});assert.match(messages.at(-1),/已保存.*未知/);
  mode='timeoutSave';calls.length=0;await c.saveList('bl','#bl',{});assert.match(messages.at(-1),/保存结果未知/);assert(!calls.some(x=>x.endsWith(' rebuild')));
  mode='fail';await c.saveList('wl','#wl',{});assert.match(messages.at(-1),/可能部分保存/);
  mode='deferred';await c.saveList('wl','#wl',{});assert.match(messages.at(-1),/多文件状态.*需核查/);
  confirm=false;calls.length=0;await c.saveList('wl','#wl',{});assert.equal(calls.length,0);
  console.log('list UI safety: OK');
}finally{assert(tmp.startsWith(path.join(os.tmpdir(),'list-ui-')));fs.rmSync(tmp,{recursive:true,force:true})}})().catch(e=>{console.error(e);process.exitCode=1});
