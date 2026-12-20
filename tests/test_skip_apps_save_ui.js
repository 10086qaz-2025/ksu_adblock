const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path'),vm=require('node:vm'),cp=require('node:child_process');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'skip-save-ui-'));
const data=path.join(tmp,'data'),bin=path.join(tmp,'bin'),mod=path.join(tmp,'module'),target=path.join(data,'skip_apps.txt');
fs.mkdirSync(data);fs.mkdirSync(bin);fs.mkdirSync(mod);
const calls=[],messages=[],button={};let mode='ok';
const env={...process.env,PATH:bin+':'+process.env.PATH};
const context=vm.createContext({DATA:data,MOD:mod,APP_SETS_READY:true,SKIP:new Set(['com.example.one','com.example.two']),
  $:()=>button,b64:s=>Buffer.from(s,'utf8').toString('base64'),busy:async(_,fn)=>fn(),toast:(s,t)=>messages.push([s,t]),
  exec:()=>{throw Error('unexpected exec')},execR:async cmd=>{
    calls.push(cmd);
    const stage=cmd.includes('guard.sh')?'guard':cmd.includes('skipapk.sh')?'sync':'save';
    if(mode===stage+'Timeout')throw Error('timeout');
    if(mode===stage+'Fail')return {code:1,out:''};
    if(stage!=='save')return {code:0,out:''};
    const r=cp.spawnSync('sh',['-c',cmd],{env,encoding:'utf8'});
    assert.equal(r.error,undefined);return {code:r.status,out:r.stdout};
  }});
context.appCanWrite=()=>context.APP_SETS_READY;
const start=html.indexOf("$('#sSkip').onclick="),end=html.indexOf('\n// 规则集：',start);
assert(start>=0&&end>start);vm.runInContext(html.slice(start,end),context);
async function click(){calls.length=0;messages.length=0;await button.onclick({currentTarget:button})}
(async()=>{try{
  fs.writeFileSync(target,'old\n');
  fs.writeFileSync(path.join(bin,'base64'),'#!/bin/sh\nprintf partial\nexit 1\n',{mode:0o755});
  await click();assert.equal(fs.readFileSync(target,'utf8'),'old\n');assert.equal(calls.length,1);assert.match(messages.at(-1)[0],/保存失败/);assert.deepEqual(fs.readdirSync(data),['skip_apps.txt']);
  fs.unlinkSync(path.join(bin,'base64'));
  for(const utility of ['mktemp','mv']){
    fs.writeFileSync(path.join(bin,utility),'#!/bin/sh\nexit 1\n',{mode:0o755});await click();
    assert.equal(fs.readFileSync(target,'utf8'),'old\n');assert.equal(calls.length,1);assert.match(messages.at(-1)[0],/保存失败/);assert.deepEqual(fs.readdirSync(data),['skip_apps.txt']);
    fs.unlinkSync(path.join(bin,utility));
  }
  await click();assert.equal(fs.readFileSync(target,'utf8'),'com.example.one\ncom.example.two\n');assert.equal(calls.length,3);assert.match(messages.at(-1)[0],/无障碍运行状态请核查/);
  context.SKIP.clear();await click();assert.equal(fs.readFileSync(target,'utf8'),'');
  fs.unlinkSync(target);fs.mkdirSync(target);await click();assert(fs.statSync(target).isDirectory());assert.equal(calls.length,1);assert.match(messages.at(-1)[0],/保存失败/);fs.rmdirSync(target);
  const shadow=path.join(tmp,'shadow');fs.writeFileSync(shadow,'shadow');fs.symlinkSync(shadow,target);await click();assert(fs.lstatSync(target).isSymbolicLink());assert.equal(fs.readFileSync(shadow,'utf8'),'shadow');assert.equal(calls.length,1);fs.unlinkSync(target);
  fs.symlinkSync(path.join(tmp,'missing'),target);await click();assert(fs.lstatSync(target).isSymbolicLink());assert.equal(calls.length,1);fs.unlinkSync(target);
  for(const stage of ['save','guard','sync'])for(const kind of ['Fail','Timeout']){
    mode=stage+kind;await click();
    if(stage==='save'){assert.equal(calls.length,1);assert.match(messages.at(-1)[0],kind==='Fail'?/保存失败/:/保存结果未知/)}
    else {assert.equal(calls.length,3);assert.match(messages.at(-1)[0],/名单已保存/);assert.match(messages.at(-1)[0],kind==='Fail'?/失败/:/结果未知/);assert.equal(messages.at(-1)[1],'warn')}
  }
  context.APP_SETS_READY=false;mode='ok';await click();assert.equal(calls.length,0);
  console.log('skip apps save UI: OK');
}finally{assert(tmp.startsWith(path.join(os.tmpdir(),'skip-save-ui-')));fs.rmSync(tmp,{recursive:true,force:true})}})().catch(e=>{console.error(e);process.exitCode=1});
