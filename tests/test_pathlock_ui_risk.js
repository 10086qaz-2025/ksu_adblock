const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path'),os=require('node:os'),child=require('node:child_process');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('// ---- 本地广告路径锁定 ----'),end=html.indexOf('// ---- 组件上传拦截 ----',start);
assert(start>=0&&end>start);
const nodes={};
function $(s){return nodes[s]||(nodes[s]={value:'com.example',textContent:'',innerHTML:'',classList:{add(){},remove(){}}})}
let commands=[],messages=[],prompts=[],answer=true,results={};
const context=vm.createContext({$,PL:'pathlock',MOD:'/module',b64:s=>Buffer.from(s).toString('base64'),
  kv:s=>Object.fromEntries(s.trim().split('\n').filter(Boolean).map(l=>l.split('='))),
  exec:async()=>'',execR:async cmd=>{commands.push(cmd);const key=cmd.startsWith('_t=$(mktemp ')?'save':cmd.split(' ')[1];const r=results[key]??{code:0,out:''};if(r instanceof Error)throw r;return r},
  ask:async s=>{prompts.push(s);return answer},busy:async(_b,fn)=>fn(),toast:(s,t)=>messages.push([s,t]),esc:s=>s});
vm.runInContext(html.slice(start,end),context);
const click=async id=>$(id).onclick({currentTarget:$(id)});
const reset=()=>{commands=[];messages=[];prompts=[];answer=true;results={}};
(async()=>{
  await context.loadPlExc();$('#plexc').value='com.example';reset();
  results.status={code:1,out:'enabled=0\nlocked=0'};await context.plStatus();assert.match($('#plstat').textContent,/未知/);assert.doesNotMatch($('#plstat').textContent,/未开启|已锁定 0/);
  results.status=new Error('timeout');await context.plStatus();assert.match($('#plstat').textContent,/未知/);
  results.status={code:0,out:'enabled=1'};await context.plStatus();assert.match($('#plstat').textContent,/已锁定 未知/);
  reset();answer=false;await click('#plOn');await click('#plOff');assert.equal(commands.length,0);assert(prompts.every(s=>/旧记录/.test(s)&&/备份/.test(s)));
  reset();results.enable={code:3,out:'locked=2\nattributes_unavailable=1\n'};await click('#plOn');assert.deepEqual(commands,['pathlock enable','pathlock status']);assert.match(messages[0][0],/1 个路径无法读取属性/);assert.equal(messages[0][1],'warn');
  reset();results.enable={code:0,out:'locked=0\nattributes_unavailable=0\n'};await click('#plOn');assert.match(messages[0][0],/未找到可锁定/);
  reset();results.enable=new Error('timeout');await click('#plOn');assert.deepEqual(commands,['pathlock enable']);assert.match(messages[0][0],/结果未知/);
  reset();results.save={code:1,out:''};await click('#plExSave');assert.deepEqual(commands.map(c=>c.startsWith('_t=$(mktemp ')?'save':c),['save']);assert.match(messages[0][0],/保存失败/);
  reset();results.save=new Error('timeout');await click('#plExSave');assert.match(messages[0][0],/结果未知/);assert.equal(commands.length,1);
  reset();answer=false;await click('#plExSave');assert.equal(commands.length,1);assert.match(messages[0][0],/已保存/);assert.match(prompts[0],/旧记录/);
  const temp=fs.mkdtempSync(path.join(os.tmpdir(),'ksu-pathlock-ui-'));
  try{
    const target=path.join(temp,'exclude.txt');fs.writeFileSync(target,'keep.original\n');
    const bad=commands[0].replaceAll('/module/rules/pathlock.exclude.txt',target).replace(Buffer.from('com.example').toString('base64'),'%%%');
    const run=child.spawnSync('sh',['-c',bad],{encoding:'utf8'});
    assert.notEqual(run.status,0);assert.equal(fs.readFileSync(target,'utf8'),'keep.original\n');
  }finally{assert(temp.startsWith(path.join(os.tmpdir(),'ksu-pathlock-ui-')));fs.rmSync(temp,{recursive:true,force:true})}
  reset();results.disable={code:1,out:'partial'};await click('#plExSave');assert(!commands.includes('pathlock enable'));assert.match(messages.at(-1)[0],/未完成.*未重锁/);
  reset();results.disable=new Error('timeout');await click('#plExSave');assert(!commands.includes('pathlock enable'));assert.match(messages.at(-1)[0],/结果未知.*未重锁/);
  reset();results.enable={code:1,out:'partial'};await click('#plExSave');assert(commands.indexOf('pathlock disable')<commands.indexOf('pathlock enable'));assert.match(messages.at(-1)[0],/重锁未完成/);
  reset();results.enable=new Error('timeout');await click('#plExSave');assert.match(messages.at(-1)[0],/重锁结果未知/);
  reset();await click('#plExSave');assert(commands.indexOf('pathlock disable')<commands.indexOf('pathlock enable'));assert.match(messages.at(-1)[0],/解锁和重锁已执行/);
  console.log('pathlock UI risk tests: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
