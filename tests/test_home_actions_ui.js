const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf("$('#bReb').onclick="),b=html.indexOf("$('#bRoll').onclick=",a);assert(a>=0&&b>a);
const cfA=html.indexOf("$('#bCheckFix').onclick="),cfB=html.indexOf("$('#bMount').onclick=",cfA);assert(cfA>=0&&cfB>cfA);
const cfSlice=html.slice(cfA,cfB);
const nodes={},messages=[],calls=[],records=[];let state={code:0,out:'enabled=1'},operation={code:1,out:''};
function $(s){return nodes[s]||(nodes[s]={hidden:true,textContent:''})}
const c=vm.createContext({$,SH:'adblock',MOD:'/module',busy:async(_b,f)=>f(),ask:async()=>true,paint:async()=>{},
  kv:s=>Object.fromEntries(s.split('\n').filter(x=>x.includes('=')).map(x=>x.split('='))),
  execR:async cmd=>{calls.push(cmd);return cmd.includes(' status')?state:operation},refresh:async()=>{},toast:(s,t)=>messages.push([s,t]),
  opRecord:{begin:()=>null,finish:(_t,f,l)=>records.push([f,l]),toast:s=>records.push(['inline',s])}});
vm.runInContext(html.slice(a,b),c);
const cfCtx=vm.createContext({$:(s)=>$(s),SH:'adblock',MOD:'/module',busy:async(_b,f)=>f(),ask:async()=>true,paint:async()=>{}
  ,execR:async cmd=>{calls.push(cmd);return operation},refresh:async()=>{},toast:(s,t)=>messages.push([s,t]),
  opRecord:{begin:()=>null,finish:(_t,f,l)=>records.push([f,l]),toast:s=>records.push(['inline',s])}});
vm.runInContext(cfSlice,cfCtx);
const click=async id=>$(id).onclick({currentTarget:{}}),reset=()=>{messages.length=0;calls.length=0;records.length=0};
(async()=>{
 state={code:1,out:'enabled=1'};await click('#bMount');assert.equal(calls.length,1);assert.match(messages.at(-1)[0],/状态未知/);
  reset();state={code:0,out:'enabled=1'};operation={code:1,out:'ok'};await click('#bMount');assert.equal(messages.at(-1)[1],'warn');assert.equal($('#hostsStageRow').hidden,false);assert(!calls.includes('adblock stage-hosts'));
  reset();operation={code:0,out:'hosts-staged-for-reboot=1\n'};await click('#bHostsStage');assert.deepEqual(calls,['adblock stage-hosts']);assert.match(messages.at(-1)[0],/没有更换正在用的规则/);
  reset();operation={code:1,out:'hosts-candidate-pending=1\n'};await click('#bHostsStage');assert.match(messages.at(-1)[0],/已保存的规则还在/);
  reset();operation={code:0,out:'hosts-visible-matches=1\nok\n'};await click('#bMount');assert.match(messages.at(-1)[0],/手机已读到/);assert.equal(messages.at(-1)[1],'warn');
  reset();operation={code:1,out:'ok'};await nodes['#bCheckFix'].onclick({currentTarget:{}});assert.match($('#checkFixResult').textContent,/检查结果不完整|检查没跑完/);assert(calls.length>0);
  reset();operation={code:0,out:' 结果：正常 3 项 · 警告 0 项 · 异常 0 项'};await nodes['#bCheckFix'].onclick({currentTarget:{}});assert.match($('#checkFixResult').textContent,/检查通过/);
  reset();operation={code:0,out:' 结果：正常 1 项 · 警告 1 项 · 异常 1 项\n✗ 有问题'};await nodes['#bCheckFix'].onclick({currentTarget:{}});assert.match($('#checkFixResult').textContent,/修复结果不完整|处理了|问题/);
  reset();operation={code:1,out:'规则已生成\nmount-failed\n'};await click('#bReb');assert.match(messages.at(-1)[0],/手机没用上/);assert.equal(messages.at(-1)[1],'warn');assert.match($('#log').textContent,/mount-failed/);
  reset();operation={code:0,out:'apply-deferred\nRules: 100\n'};await click('#bReb');assert.match(messages.at(-1)[0],/这次没切换/);
  reset();operation={code:0,out:''};await click('#bReb');assert.match(messages.at(-1)[0],/没确认/);
  reset();operation={code:0,out:'Rules: 100\nLive: 100\n'};await click('#bReb');assert.match(messages.at(-1)[0],/检查手机是否用上/);
  reset();calls.length=0;operation={code:0,out:' 结果：正常 1 项 · 警告 0 项 · 异常 0 项'};await nodes['#bCheckFix'].onclick({currentTarget:{}});assert.match($('#checkFixResult').textContent,/检查通过/);
  // 全局捕获点击对没有 data-nc 的按钮会先弹通用确认；已绑定处理函数的按钮必须显式声明
  // 自己会确认，避免「先通用确认、再自己的确认」看起来像点了没反应。
  for(const id of ['bUpd','bReb','bHostsStage','bShare','bReport','cAdd','sSkip','sMon','bScan','bWeak','bBulkS','bBulkAll','sApply','sDisc','oStart','oStop','oClear','sApps','sWl','sBl','opConsentYes','opConsentNo']){
    const tag=(html.match(new RegExp('<button[^>]*id="'+id+'"[^>]*>'))||[''])[0];
    assert(tag.includes('data-nc="1"'), id+' 缺少 data-nc');
  }
 console.log('home action failure handling: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
