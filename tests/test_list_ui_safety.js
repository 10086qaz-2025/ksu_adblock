const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path'),vm=require('node:vm'),cp=require('node:child_process');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'list-ui-'));
const data=path.join(tmp,'data'),bin=path.join(tmp,'bin'),mod=path.join(tmp,'module');
fs.mkdirSync(data);fs.mkdirSync(bin);fs.mkdirSync(path.join(mod,'scripts'),{recursive:true});
let script=fs.readFileSync(path.join(__dirname,'../scripts/blacklist.sh'),'utf8');
for(const p of ['/data','/system','/sdcard','/storage'])script=script.replaceAll(p,tmp+p);
fs.writeFileSync(path.join(mod,'scripts/blacklist.sh'),script);
const target=path.join(data,'blacklist.txt');
const nodes={'#wl':{value:''},'#bl':{value:''}},messages=[],calls=[];
let mode='ok',confirm=true,readFail='';
const env={...process.env,ADB_DATA:data,PATH:bin+':'+process.env.PATH};
const c=vm.createContext({window:{__tabHooks:{}},DATA:data,MOD:mod,SH:'fake-adblock',
  $:s=>nodes[s],b64:s=>Buffer.from(s,'utf8').toString('base64'),atob:s=>Buffer.from(s,'base64').toString('binary'),escape,decodeURIComponent,
  busy:async(_,fn)=>fn(),ask:async()=>confirm,toast:s=>messages.push(s),refresh:async()=>{},exec:()=>{throw Error('unexpected exec')},
  markSaveOk:()=>{},execR:async cmd=>{calls.push(cmd);
    if(cmd.startsWith('cat ')){if(readFail==='wl')return {code:1,out:''};return {code:0,out:fs.readFileSync(cmd.slice(4),'utf8')}}
    if(cmd.includes('blacklist.sh')){if(readFail==='bl'&&cmd.endsWith(' read'))return {code:1,out:''};if(mode==='truncated'&&cmd.endsWith(' read'))return {code:0,out:'BYTES:4\nb2xk'};if(mode==='timeoutSave'&&cmd.includes(' save '))throw Error('timeout');const r=cp.spawnSync('sh',['-c',cmd],{env,encoding:'utf8'});return {code:r.status,out:r.stdout}}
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
  const bl=await c.window.adb.get('bl');assert.equal(bl.text,'old\n');assert.equal(bl.base,Buffer.from('old\n').toString('base64'));
  mode='truncated';await assert.rejects(c.window.adb.get('bl'));mode='ok';
  calls.length=0;readFail='bl';c.window.__tabHooks.lists();c.window.__tabHooks.lists();await tick();
  assert.equal(c.window.__wlLoaded,true);assert(!c.window.__blLoaded);assert.equal(nodes['#wl'].value,'# comment\n\nexample.org\n');
  assert.equal(calls.filter(x=>x.endsWith('blacklist.sh read')).length,1);
  calls.length=0;await c.saveList('wl','#wl',{});assert(calls.some(x=>x.includes('wl_save')));
  calls.length=0;await c.saveList('bl','#bl',{});assert.equal(calls.length,0);
  readFail='';nodes['#bl'].value='pre-edit';c.window.__tabHooks.lists();await tick();assert(!c.window.__blLoaded);assert.equal(nodes['#bl'].value,'pre-edit');assert.match(messages.at(-1),/加载前已有输入/);
  nodes['#bl'].value='';calls.length=0;c.window.__tabHooks.lists();c.window.__tabHooks.lists();await tick();assert.equal(c.window.__blLoaded,true);assert.equal(calls.filter(x=>x.startsWith('cat ')).length,0);assert.equal(calls.filter(x=>x.endsWith('blacklist.sh read')).length,1);assert.equal(nodes['#bl'].value,'old\n');
  // The opposite failure must not block a safely loaded blacklist.
  c.window.__wlLoaded=false;c.window.__blLoaded=false;nodes['#wl'].value='';nodes['#bl'].value='';readFail='wl';calls.length=0;
  c.window.__tabHooks.lists();await tick();assert(!c.window.__wlLoaded);assert.equal(c.window.__blLoaded,true);
  calls.length=0;await c.saveList('wl','#wl',{});assert.equal(calls.length,0);
  calls.length=0;await c.saveList('bl','#bl',{});assert(calls.some(x=>x.includes(' save ')));
  readFail='';nodes['#wl'].value='user edit';c.window.__tabHooks.lists();await tick();
  assert(!c.window.__wlLoaded);assert.equal(nodes['#wl'].value,'user edit');assert.equal(c.window.__blLoaded,true);
  nodes['#wl'].value='';c.window.__tabHooks.lists();await tick();assert.equal(c.window.__wlLoaded,true);assert.equal(c.window.__blLoaded,true);
  nodes['#bl'].value='new\n';fs.writeFileSync(path.join(bin,'base64'),'#!/bin/sh\nprintf partial\nexit 1\n',{mode:0o755});calls.length=0;await c.saveList('bl','#bl',{});assert.equal(fs.readFileSync(target,'utf8'),'old\n');assert(!calls.some(x=>x.endsWith(' rebuild')));assert.match(messages.at(-1),/保存失败/);
  fs.unlinkSync(path.join(bin,'base64'));calls.length=0;await c.saveList('bl','#bl',{});assert.equal(fs.readFileSync(target,'utf8'),'new\n');assert(calls.some(x=>x.endsWith(' rebuild')));assert.match(messages.at(-1),/查某一条/);
  mode='fail';await c.saveList('bl','#bl',{});assert.match(messages.at(-1),/已保存.*没确认/);
  mode='deferred';await c.saveList('bl','#bl',{});assert.match(messages.at(-1),/没有切换/);
  mode='timeout';await c.saveList('bl','#bl',{});assert.match(messages.at(-1),/已保存.*没收到/);
  mode='timeoutSave';calls.length=0;await c.saveList('bl','#bl',{});assert.match(messages.at(-1),/保存结果未知/);assert.equal(c.window.__blacklistBase,null);assert(!calls.some(x=>x.endsWith(' rebuild')));
  // @@||domain^ 写法在保存白名单时转成普通域名（只取域名），不改其它文本
  nodes['#wl'].value='@@||ads.example^\nkeep.example';calls.length=0;
  await c.saveList('wl','#wl',{});
  assert(calls.some(x=>x.includes('wl_save')),'wl_save called');
  mode='ok';c.window.__blacklistBase=(await c.window.adb.get('bl')).base;
  const append=cp.spawnSync('sh',[path.join(mod,'scripts/blacklist.sh'),'append','parallel.example'],{env,encoding:'utf8'});assert.equal(append.status,0);
  const concurrent=fs.readFileSync(target,'utf8');nodes['#bl'].value='stale edit\n';calls.length=0;
  await c.saveList('bl','#bl',{});assert.match(messages.at(-1),/其他操作修改/);assert.equal(c.window.__blacklistBase,null);assert.equal(fs.readFileSync(target,'utf8'),concurrent);assert(!calls.some(x=>x.endsWith(' rebuild')));
  mode='fail';await c.saveList('wl','#wl',{});assert.match(messages.at(-1),/可能部分保存/);
  mode='deferred';await c.saveList('wl','#wl',{});assert.match(messages.at(-1),/多文件状态.*需核查/);
  confirm=false;calls.length=0;await c.saveList('wl','#wl',{});assert.equal(calls.length,0);
  console.log('list UI safety: OK');
}finally{assert(tmp.startsWith(path.join(os.tmpdir(),'list-ui-')));fs.rmSync(tmp,{recursive:true,force:true})}})().catch(e=>{console.error(e);process.exitCode=1});
