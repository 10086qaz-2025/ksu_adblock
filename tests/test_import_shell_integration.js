// Integration test: real shell and skiprules.sh, all paths under an isolated temp directory.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const {exec} = require('node:child_process');
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'ksu-import-integration-'));
const mod = path.join(root,'mod'), data = path.join(root,'state');
fs.mkdirSync(path.join(mod,'scripts'), {recursive:true});
fs.mkdirSync(data);
fs.copyFileSync(path.join(__dirname,'../scripts/skiprules.sh'), path.join(mod,'scripts/skiprules.sh'));
const html = fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('async function saveRuleSet('),end=html.indexOf('\nlet RULESET=',start);
assert(start>=0 && end>start);
let failWrite=false, writes=0;
const messages=[];
const run = cmd => new Promise(resolve=>exec(cmd,{env:{...process.env,ADB_DATA:data},timeout:60000,maxBuffer:4*1024*1024},
  (err,stdout,stderr)=>resolve({code:err?(typeof err.code==='number'?err.code:1):0,out:stdout+stderr})));
const ctx=vm.createContext({DATA:data,MOD:mod,SR:`sh ${mod}/scripts/skiprules.sh`,CURSRC:'',
  b64:s=>Buffer.from(s,'utf8').toString('base64'), toast:(...x)=>messages.push(x), $:()=>null,
  execR:async cmd=>{if(cmd.startsWith("printf '%s' '") && ++writes===2 && failWrite)return {code:1,out:'injected'};return run(cmd)},
  exec:async cmd=>(await run(cmd)).out, rulesLoad:async()=>{},skipStatus:async()=>{},apkRefresh:async()=>{}});
vm.runInContext(html.slice(start,end),ctx);
(async()=>{
  const lines=Array.from({length:6500},(_,i)=>`com.example.app|skip-ad-${i}`);
  assert(Buffer.byteLength(lines.join('\n'))>128*1024);
  await ctx.saveRuleSet(lines,'jtj','large',true);
  assert(messages.some(x=>/已导入并启用/.test(x[0])));
  assert.equal(fs.readFileSync(path.join(data,'skip_rules.txt'),'utf8'),lines.join('\n')+'\n');
  const before=fs.readFileSync(path.join(data,'skip_rules.txt'),'utf8');
  failWrite=true;writes=0;messages.length=0;
  await ctx.saveRuleSet(lines,'jtj','fail',true);
  assert(messages.some(x=>/保存失败/.test(x[0])));
  assert.equal(fs.readFileSync(path.join(data,'skip_rules.txt'),'utf8'),before);
  assert(!fs.readdirSync(data).some(x=>x.startsWith('.imp.')));
  console.log('real shell >128KB import and injected write failure: OK');
})().finally(()=>fs.rmSync(root,{recursive:true,force:true})).catch(e=>{console.error(e);process.exitCode=1});
