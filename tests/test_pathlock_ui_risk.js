const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('// ---- 本地广告路径锁定 ----'),end=html.indexOf('// ---- 组件上传拦截 ----',start);
assert(start>=0&&end>start);
const nodes={};
function $(s){return nodes[s]||(nodes[s]={value:'com.example',textContent:'',innerHTML:'',classList:{add(){},remove(){}}})}
let commands=[],messages=[],prompts=[],answer=true,results={};
const context=vm.createContext({$,PL:'pathlock',MOD:'/module',b64:s=>Buffer.from(s).toString('base64'),
  kv:s=>Object.fromEntries(s.trim().split('\n').filter(Boolean).map(l=>l.split('='))),
  execR:async cmd=>{commands.push(cmd);const r=results[cmd.split(' ')[1]]??{code:0,out:''};if(r instanceof Error)throw r;return r},
  ask:async s=>{prompts.push(s);return answer},busy:async(_b,fn)=>fn(),toast:(s,t)=>messages.push([s,t]),esc:s=>s});
vm.runInContext(html.slice(start,end),context);
const click=async id=>$(id).onclick({currentTarget:$(id)});
const reset=()=>{commands=[];messages=[];prompts=[];answer=true;results={}};
(async()=>{
  results['exclude-show']={code:1,out:''};await context.loadPlExc();await click('#plExSave');
  assert.deepEqual(commands,['pathlock exclude-show']);assert.match(messages.at(-1)[0],/不能保存/);
  reset();results['exclude-show']={code:4,out:''};results['exclude-defaults']={code:0,out:'# comment\ncom.example\n'};
  await context.loadPlExc();assert.deepEqual(commands,['pathlock exclude-show','pathlock exclude-defaults']);
  assert.equal($('#plexc').value,'com.example\n');assert.match(messages.at(-1)[0],/尚未生效/);
  reset();answer=false;await click('#plExSave');assert.deepEqual(commands,[]);assert.match(prompts[0],/补齐/);
  reset();results['exclude-setup']={code:0,out:'saved\n'};await click('#plExSave');
  assert.deepEqual(commands,["pathlock exclude-setup 'Y29tLmV4YW1wbGUK'"]);assert.match(messages.at(-1)[0],/没有开关路径锁定/);
  $('#plexc').value='com.example';reset();
  results.status={code:1,out:'enabled=0\nlocked=0'};await context.plStatus();assert.match($('#plstat').textContent,/未知/);assert.doesNotMatch($('#plstat').textContent,/未开启|已锁定 0/);
  results.status=new Error('timeout');await context.plStatus();assert.match($('#plstat').textContent,/未知/);
  results.status={code:0,out:'enabled=1'};await context.plStatus();assert.match($('#plstat').textContent,/已锁定 未知/);
  results.status={code:0,out:'enabled=1\nexclusions=missing'};await context.plStatus();assert.match($('#plstat').textContent,/已阻止新增锁定/);
  reset();answer=false;await click('#plOn');await click('#plOff');assert.equal(commands.length,0);assert(prompts.every(s=>/旧记录/.test(s)&&/备份/.test(s)));
  reset();results.enable={code:3,out:'locked=2\nattributes_unavailable=1\n'};await click('#plOn');assert.deepEqual(commands,['pathlock enable','pathlock status','pathlock list 20']);assert.match(messages[0][0],/1 个路径无法读取属性/);assert.equal(messages[0][1],'warn');
  reset();results.enable={code:0,out:'locked=0\nattributes_unavailable=0\n'};await click('#plOn');assert.match(messages[0][0],/未找到可锁定/);
  reset();results.enable=new Error('timeout');await click('#plOn');assert.deepEqual(commands,['pathlock enable']);assert.match(messages[0][0],/结果未知/);
  reset();results['exclude-save']={code:1,out:''};await click('#plExSave');assert.deepEqual(commands,["pathlock exclude-save 'Y29tLmV4YW1wbGU='"]);assert.match(messages[0][0],/保存未确认/);
  reset();results['exclude-save']=new Error('timeout');await click('#plExSave');assert.match(messages[0][0],/结果未知/);assert.equal(commands.length,1);
  reset();await click('#plExSave');assert.match(messages[0][0],/保存未确认/);
  reset();results['exclude-save']={code:0,out:'saved\n'};await click('#plExSave');assert.equal(commands.length,1);assert.match(messages[0][0],/没有开关路径锁定/);assert.deepEqual(prompts,[]);
  console.log('pathlock UI risk tests: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
