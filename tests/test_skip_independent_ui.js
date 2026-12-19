const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const card=html.slice(html.indexOf('<div class="card" id="skipCard">'),html.indexOf('<div class="card" id="spCard">'));
for(const text of ['开启独立控制后','开屏跳过总开关只管自动点击','旧配置需先确认一次','规则已启用只表示规则配置开启','另一个可选的辅助方案','默认关','重复点击'])assert(card.includes(text),text);
const start=html.indexOf('const SKIP_CONTROL='),end=html.indexOf('async function skipStatus()',start);
assert(start>=0&&end>start);
async function scenario(action,confirm,opts={}){
  const calls=[],prompts=[],messages=[],nodes={};let statusCalls=0;
  const $=id=>nodes[id]||(nodes[id]={textContent:''});
  const ctx=vm.createContext({MOD:'/module',$,busy:async(_,fn)=>fn(),ask:async s=>(prompts.push(s),confirm),toast:(s,t)=>messages.push([s,t]),
    execR:async cmd=>{calls.push(cmd);if(cmd.endsWith(' status')){statusCalls++;if(opts.throwStatus)throw Error('timeout');return {code:opts.statusCode||0,out:opts.status||`state=${action==='enable'?'on':'off'}\nmode=independent\n`}}if(opts.throwAction)throw Error('timeout');return {code:opts.fail?1:0,out:''}}});
  vm.runInContext(html.slice(start,end),ctx);
  await nodes[action==='enable'?'#skipEnable':'#skipDisable'].onclick({currentTarget:{}});
  assert(prompts[0].includes('系统无障碍授权与规则'));assert(prompts[0].includes('hosts 不受影响'));assert(prompts[0].includes('无障碍/手势点击'));
  if(action==='enable')assert(prompts[0].includes('空暂停标记'));
  assert.equal(calls.some(x=>x.endsWith(' '+action)),confirm);
  assert.equal(statusCalls,confirm?1:0);
  if(confirm&&(opts.fail||opts.throwAction||opts.throwStatus||opts.statusCode||opts.status))assert(messages.some(x=>x[1]==='warn'));
  return {nodes,calls,messages,ctx};
}
(async()=>{
  for(const action of ['enable','disable'])for(const confirm of [true,false])await scenario(action,confirm);
  await scenario('enable',true,{fail:true});await scenario('disable',true,{throwAction:true});await scenario('enable',true,{throwStatus:true});
  const bad=await scenario('enable',true,{status:'state=on\nstate=off\nmode=independent'});assert(bad.nodes['#skipControlStatus'].textContent.includes('未知'));
  const legacy=await scenario('enable',true,{status:'state=unknown\nmode=legacy'});assert(legacy.nodes['#skipControlStatus'].textContent.includes('遗留状态'));
  const read=await scenario('enable',false);await vm.runInContext('skipControlStatus()',read.ctx);assert.equal(read.calls.length,1);assert(read.calls[0].endsWith(' status'));
  console.log('independent skip UI: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
