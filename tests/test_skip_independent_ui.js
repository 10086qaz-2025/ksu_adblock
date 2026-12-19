const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const card=html.slice(html.indexOf('<div class="card" id="skipCard">'),html.indexOf('<div class="card" id="spCard">'));
for(const text of ['开启独立控制后','这个总开关只管自动点击','旧配置需先确认一次','规则已启用只代表配置开启','另一个可选的辅助方案','默认关','重复点击','无障碍服务','安装组件','卸载组件','点击记录'])assert(card.includes(text),text);
assert(card.includes('id="skipToggle"'),'开屏跳过总开关应改为单个开关');
assert(!card.includes('id="skipEnable"')&&!card.includes('id="skipDisable"'),'不应再有开启/关闭两个文字按钮');
const start=html.indexOf('const SKIP_CONTROL='),end=html.indexOf('async function skipStatus()',start);
assert(start>=0&&end>start);
async function scenario(want,confirm,opts={}){
  const calls=[],prompts=[],messages=[],nodes={};let statusCalls=0;
  const $=id=>nodes[id]||(nodes[id]={textContent:'',checked:false,disabled:false,addEventListener:(t,fn)=>nodes[id]['_ev_'+t]=fn});
  const ctx=vm.createContext({MOD:'/module',APK:'sh /module/scripts/skipapk.sh',$,busy:async(_,fn)=>fn(),apkRefresh:async()=>{},ask:async s=>(prompts.push(s),confirm),toast:(s,t)=>messages.push([s,t]),
    execR:async cmd=>{calls.push(cmd);if(cmd.endsWith(' status')){statusCalls++;if(opts.throwStatus)throw Error('timeout');return {code:opts.statusCode||0,out:opts.status||`state=${want?'on':'off'}\nmode=independent\n`}}if(opts.throwAction)throw Error('timeout');return {code:opts.fail?1:0,out:''}}});
  vm.runInContext(html.slice(start,end),ctx);
  const toggle=nodes['#skipToggle'];
  toggle.checked=want;
  await toggle['_ev_change']({target:toggle});
  const action=want?'enable':'disable';assert.equal(calls.some(x=>x.endsWith(' '+action)),confirm);assert.equal(calls.some(x=>x.includes('skip_control.sh')&&x.endsWith(' '+action)),confirm);assert.equal(calls.some(x=>x.includes('skipapk.sh')),confirm,'应由界面主动联动无障碍授权');
  return {nodes,calls,messages,ctx};
}
(async()=>{
  for(const want of [true,false])for(const confirm of [true,false])await scenario(want,confirm);
  await scenario(true,true,{fail:true});await scenario(false,true,{throwAction:true});await scenario(true,true,{throwStatus:true});
  const bad=await scenario(true,false,{status:'state=on\nstate=off\nmode=independent'});await vm.runInContext('skipControlStatus()',bad.ctx);assert(bad.nodes['#skipControlStatus'].textContent.includes('未知'));
  const legacy=await scenario(true,false,{status:'state=unknown\nmode=legacy'});await vm.runInContext('skipControlStatus()',legacy.ctx);assert(legacy.nodes['#skipControlStatus'].textContent.includes('旧配置待确认'));
  console.log('independent skip UI: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
