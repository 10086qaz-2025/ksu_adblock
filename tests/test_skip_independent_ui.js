const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const card=html.slice(html.indexOf('<div class="card" id="skipCard">'),html.indexOf('<div class="card" id="spCard">'));
for(const text of ['开屏跳过总开关','说明这个开关的作用','备用跳过方式（默认关闭）','重复点击','无障碍服务','安装组件','卸载组件','看跳过记录'])assert(card.includes(text),text);
assert.match(card,/不想用无障碍组件，可按需试试这个办法/,'手势兜底应说明可独立使用');
assert(card.includes('id="skipToggle"'),'开屏跳过总开关应改为单个开关');
assert(!card.includes('id="skipEnable"')&&!card.includes('id="skipDisable"'),'不应再有开启/关闭两个文字按钮');
const start=html.indexOf('const SKIP_CONTROL='),end=html.indexOf('async function skipStatus()',start);
assert(start>=0&&end>start);
async function scenario(want,confirm,opts={}){
  const calls=[],prompts=[],messages=[],nodes={};let statusCalls=0;
  const $=id=>nodes[id]||(nodes[id]={textContent:'',checked:false,disabled:false,addEventListener:(t,fn)=>nodes[id]['_ev_'+t]=fn});
  const ctx=vm.createContext({MOD:'/module',APK:'sh /module/scripts/skipapk.sh',$,busy:async(_,fn)=>fn(),apkRefresh:async()=>{},ask:async s=>(prompts.push(s),confirm),toast:(s,t)=>messages.push([s,t]),
    execR:async cmd=>{calls.push(cmd);if(cmd.endsWith(' status')){statusCalls++;if(opts.throwStatus)throw Error('timeout');return {code:opts.statusCode||0,out:(statusCalls===1&&opts.initial)||opts.status||`state=${want?'on':'off'}\nmode=independent\nreason=${want?'policy-on':'markers-off'}\n`}}if(cmd.includes('skipapk.sh')){if(opts.throwAuth)throw Error('timeout');return {code:opts.failAuth?1:0,out:want?'enabled':'disabled'}}if(opts.throwAction)throw Error('timeout');return {code:opts.fail?1:0,out:''}}});
  vm.runInContext(html.slice(start,end),ctx);
  if(opts.initial)await vm.runInContext('skipControlStatus()',ctx);
  const toggle=nodes['#skipToggle'];
  if(opts.setup){
    const button=nodes[want?'#skipSetupOn':'#skipSetupOff'];
    assert(toggle.disabled,'未建立独立开关前不能使用普通开关');
    assert(!nodes['#skipSetup'].hidden&&!button.hidden);
    await button['_ev_click']({currentTarget:button});
    if(confirm&&!opts.fail)assert(nodes['#skipSetup'].hidden&&!toggle.disabled);
  }else{
    toggle.checked=want;
    await toggle['_ev_change']({target:toggle});
  }
  const action=want?'enable':'disable';assert.equal(calls.some(x=>x.includes('skip_control.sh')&&x.endsWith(' '+action)),confirm);assert.equal(calls.some(x=>x.includes('skipapk.sh')),confirm&&!opts.fail&&!opts.throwAction&&!opts.throwStatus&&!opts.statusCode&&!opts.mismatch,'仅在策略确认后联动无障碍授权');
  return {nodes,calls,messages,ctx};
}
(async()=>{
  for(const want of [true,false])for(const confirm of [true,false])await scenario(want,confirm);
  await scenario(true,true,{fail:true});await scenario(false,true,{throwAction:true});await scenario(true,true,{throwStatus:true});
  const mismatch=await scenario(true,true,{mismatch:true,status:'state=off\nmode=independent\nreason=markers-off\n'});assert.match(mismatch.messages[0][0],/未修改无障碍授权/);
  const failAuth=await scenario(true,true,{failAuth:true});assert.match(failAuth.messages[0][0],/授权操作未确认/);
  const unknownAuth=await scenario(false,true,{throwAuth:true});assert.match(unknownAuth.messages[0][0],/授权操作结果未知/);
  const bad=await scenario(true,false,{status:'state=on\nstate=off\nmode=independent'});await vm.runInContext('skipControlStatus()',bad.ctx);assert(bad.nodes['#skipControlStatus'].textContent.includes('未知'));
  const legacy='state=unknown\nmode=legacy\nreason=legacy-ready';
  for(const want of [true,false])for(const confirm of [true,false])await scenario(want,confirm,{initial:legacy,setup:true});
  const repair='state=unknown\nmode=independent\nreason=inconsistent-markers';
  const onlyOff=await scenario(false,false,{initial:repair,setup:true});assert(onlyOff.nodes['#skipSetupOn'].hidden);
  await scenario(false,true,{initial:repair,setup:true});
  for(const [reason,text] of [['component-not-installed','未安装'],['invalid-marker','记录异常'],['transaction-or-lock','尚未确认'],['directory-unavailable','目录不可用']]){
    const blocked=await scenario(false,false,{status:`state=unknown\nmode=legacy\nreason=${reason}`});
    await vm.runInContext('skipControlStatus()',blocked.ctx);
    assert.match(blocked.nodes['#skipControlStatus'].textContent,new RegExp(text));
    assert(blocked.nodes['#skipSetup'].hidden&&blocked.nodes['#skipToggle'].disabled);
    const btn=blocked.nodes['#skipSetupOff'];
    await btn['_ev_click']({currentTarget:btn});
    assert(blocked.calls.every(x=>x.endsWith(' status')));
  }
  console.log('independent skip UI: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
