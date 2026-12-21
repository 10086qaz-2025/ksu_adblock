const assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const rules=html.slice(html.indexOf('let RULESET=[], CURSRC='),html.indexOf("bindFold('#fdToggle'"));
const schedule=html.slice(html.indexOf('  const APP_JOBS={'),html.indexOf('  // sessionStorage 的恢复发生在注册之前'));
assert(rules.includes('async function rulesLoad()')&&schedule.includes('window.__tabHooks.apps='));
const tick=()=>new Promise(resolve=>setImmediate(resolve));

async function test(){
  let rejectList=false;
  const calls=[],dom={
    '#srcSwitch':{},'#srcHint':{},'#ruleSourceStatus':{},'#ruleList':{innerHTML:''},
    '#ruleFold':{open:true,addEventListener(){}},'#appsSnapshotInfo':{},'#appsSnapshotTitle':{},'#appsSnapshotCard':{dataset:{}},'#appsStatusRefresh':{}
  };
  const context=vm.createContext({
    $:s=>dom[s],esc:s=>String(s),SR:'skiprules',MOD:'/module',busy:(_e,fn)=>fn(),toast:()=>{},window:{requestAnimationFrame:cb=>queueMicrotask(cb)},curTab:'apps',document:{hidden:false,addEventListener(){}},
    execR:async cmd=>{
      calls.push(cmd);
      if(cmd==='sh /module/scripts/appstatus_snapshot.sh read')return {code:1,out:''};
      if(cmd==='skiprules list'){
        if(rejectList)throw Error('bridge rejected');
        return {code:0,out:'r1|李跳跳|jtj|1|482\n'};
      }
      if(cmd==='skiprules src')return {code:0,out:'jtj'};
      throw Error('unexpected '+cmd);
    },
    skipStatus:async()=>{calls.push('skip status')},
    apkRefresh:async()=>{calls.push('apk status')},skipControlStatus:async()=>{calls.push('skip control')},
    loadSkipRules:()=>vm.runInContext('rulesLoad()',context),
    loadApps:()=>calls.push('apps'),sleep:async()=>{},
    monStatus:async()=>{},loadCands:async()=>{},splashStatus:async()=>{},
    observeStatus:async()=>{},loadObserve:async()=>{},sysStatus:async()=>{},
    impStatus:async()=>{},plStatus:async()=>{},fwStatus:async()=>{},
    loadPlExc:async()=>{},loadPathlock:async()=>{}
  });
  vm.runInContext(rules,context);
  vm.runInContext('(function(){'+schedule+'})()',context);
  context.window.__tabHooks.apps();
  for(let i=0;i<5;i++)await tick();
  assert(!calls.includes('apps'),'进入应用页不应抢先扫描全部应用');
  assert.deepEqual(calls,['sh /module/scripts/appstatus_snapshot.sh read'],'切页只读后台摘要');
  assert(dom['#appsSnapshotInfo'].textContent.includes('状态未知'));
  await dom['#appsStatusRefresh'].onclick({currentTarget:dom['#appsStatusRefresh']});
  assert(calls.indexOf('skiprules list')<calls.indexOf('skip status'));
  assert(dom['#ruleList'].innerHTML.includes('data-rid="r1"')&&!dom['#ruleList'].innerHTML.includes('482 个关键词'),'规则行不再重复显示关键词数量');assert(dom['#srcHint'].textContent.includes('482 个关键词'));
  assert(calls.includes('apk status'));
  context.window.__tabHooks.apps();await tick();await tick();
  assert.equal(calls.filter(x=>x==='skiprules list').length,1,'再次切页不执行实时检查');
  assert(!calls.some(x=>/\b(apply|sync)\b/.test(x)));

  // 新页面读取失败不伪装为空列表，重新进入应用页可重试。
  const before=calls.length;
  rejectList=true;await dom['#appsStatusRefresh'].onclick({currentTarget:dom['#appsStatusRefresh']});
  assert(dom['#srcHint'].textContent.includes('读取失败'));
  assert(dom['#ruleList'].innerHTML.includes('data-rid="r1"'),'失败保留旧内容');
  rejectList=false;await dom['#appsStatusRefresh'].onclick({currentTarget:dom['#appsStatusRefresh']});
  assert.equal(calls.slice(before).filter(x=>x==='skiprules list').length,2);
  assert(dom['#srcHint'].textContent.includes('482 个关键词'));
  assert(!calls.some(x=>/\b(apply|sync)\b/.test(x)));
  assert(!html.includes('setTimeout(apkRefresh,300)'),'不重复启动 APK 状态');
  // 使用真实启动 IIFE，模拟首页 refresh 永远不返回。
  const start=html.indexOf('(async()=>{\n  try{await F.init()}');
  const end=html.indexOf('\n</script>',start);
  assert(start>=0&&end>start);
  const pending=new Promise(()=>{}),bootCalls=[],bootDom={};
  const boot=vm.createContext({
    window:{requestAnimationFrame:cb=>queueMicrotask(cb)},document:{hidden:false,addEventListener(){}},curTab:'home',HOMEK:{},F:{init:async()=>{}},
    pillOn(){},pillOff(){},paint:async()=>{},refresh:()=>{bootCalls.push('refresh');return pending},
    loadStats:async()=>{},$:(s)=>s==='#skel'?null:(bootDom[s]||(bootDom[s]={dataset:{}})),MOD:'/module',execR:async()=>({code:1,out:''}),busy:(_e,fn)=>fn(),toast:()=>{},
    loadSkipRules:async()=>{bootCalls.push('rules');if(bootCalls.filter(x=>x==='rules').length===1)throw Error('reject')},
    apkRefresh:async()=>bootCalls.push('apk'),skipControlStatus:async()=>{},loadApps(){},sleep:async()=>{},
    monStatus:async()=>{},loadCands:async()=>{},skipStatus:async()=>{},splashStatus:async()=>{},
    observeStatus:async()=>{},loadObserve:async()=>{},sysStatus:async()=>{},impStatus:async()=>{},
    plStatus:async()=>{},fwStatus:async()=>{},loadPlExc:async()=>{},loadPathlock:async()=>{},suspendStatus:async()=>{},
    setTimeout:(fn,ms)=>{if(ms===0)queueMicrotask(fn);return 1}
  });
  vm.runInContext(html.slice(start,end),boot);
  for(let i=0;i<3;i++)await tick();
  assert(bootCalls.includes('refresh'));
  assert.equal(typeof boot.window.__tabHooks.apps,'function','首页 refresh 未返回时已注册');
  boot.curTab='apps';boot.window.__tabHooks.apps();for(let i=0;i<3;i++)await tick();
  assert(!bootCalls.includes('rules')&&!bootCalls.includes('apk'),'切页不执行实时检查');
  await bootDom['#appsStatusRefresh'].onclick({currentTarget:bootDom['#appsStatusRefresh']});
  assert(bootCalls.includes('apk'),'规则任务失败不应阻止其他状态加载');
  await bootDom['#appsStatusRefresh'].onclick({currentTarget:bootDom['#appsStatusRefresh']});
  assert.equal(bootCalls.filter(x=>x==='rules').length,2,'首页挂起时失败可回页重试');
  assert(bootCalls.includes('apk'),'规则重试成功后继续加载');
  console.log('规则优先加载、失败重试与只读调度: OK');
}
test().catch(e=>{console.error(e);process.exitCode=1});
