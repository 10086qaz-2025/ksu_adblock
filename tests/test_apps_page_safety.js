const fs=require('fs'),vm=require('vm'),assert=require('assert');
const html=fs.readFileSync(require('path').join(__dirname,'../webroot/index.html'),'utf8');
const slice=(a,b)=>{const i=html.indexOf(a),j=html.indexOf(b,i);assert(i>=0&&j>i);return html.slice(i,j)};
async function handler(source,id,replies,extra={}){
 const el={checked:false,disabled:false,textContent:'',innerHTML:'',addEventListener(_e,fn){this.fn=fn}},events=[],commands=[];
 const ctx={console,Set,Number,String,Error,Math,Array,Promise,EXC:new Set(['com.example.app']),APPS:[],DATA:'/data/test',MOD:'/module',LS:'learn',SH:'adblock',SP:'splash',NAME:{},BUILTIN_NAMES:{},
  $:()=>el,appCanWrite:()=>true,b64:s=>Buffer.from(s).toString('base64'),busy:(_e,fn)=>fn(),sleep:async()=>{},refresh:async()=>{},ask:async()=>true,kv:s=>Object.fromEntries(s.trim().split('\n').map(l=>l.split('='))),excText:()=>'',esc:s=>s,
  toast:(...x)=>events.push(x),execR:async cmd=>{commands.push(cmd);const r=replies.shift();if(r instanceof Error)throw r;return r||{code:1,out:''}},...extra};
 vm.runInNewContext(source,ctx);await (el.fn?el.fn({target:el}):el.onclick({currentTarget:el}));return {el,events,commands};
}
(async()=>{
 const save=slice("$('#sApps').onclick",'// ---- 应用广告监控');
 let x=await handler(save,'sApps',[{code:1,out:''}]);assert.equal(x.commands.length,1);assert(x.commands[0].includes('mktemp'));assert(x.commands[0].includes('mv -f'));assert(x.events[0][0].includes('失败'));
 x=await handler(save,'sApps',[{code:0,out:''},{code:0,out:'wrong'}]);assert.equal(x.commands.length,2);assert(x.events[0][0].includes('回读未确认'));
 x=await handler(save,'sApps',[{code:0,out:''},{code:0,out:'com.example.app\n'},{code:1,out:''},{code:0,out:'watcher=1\npaused=0'}]);assert(x.events.at(-1)[0].includes('守护请求失败'));
 const toggle=slice("$('#tAutoLearn').addEventListener",'async function runScan');
 x=await handler(toggle,'tAutoLearn',[{code:1,out:''},{code:0,out:'auto=0'}]);assert(x.events[0][0].includes('未确认'));
 x=await handler(toggle,'tAutoLearn',[{code:0,out:''},new Error('timeout')]);assert(x.el.disabled);assert(x.events[0][0].includes('未知'));
 const scan=slice("$('#sDisc').onclick", "$('#spcand').addEventListener");
 x=await handler(scan,'sDisc',[{code:0,out:'/data/test/.discover-ui.abcdefghij'},...Array(45).fill({code:0,out:'com.example.app|cache|42\n'})]);assert(x.el.textContent.includes('未知'));assert(!x.events.some(e=>e[0].includes('扫描完成')));
 x=await handler(scan,'sDisc',[{code:0,out:'/data/test/.discover-ui.abcdefghij'},{code:0,out:'com.example.app|cache|42\n\nDISCOVER_EXIT=1\n'},{code:0,out:''}]);assert(x.events[0][0].includes('失败'));
  x=await handler(scan,'sDisc',[{code:0,out:'/data/test/.discover-ui.abcdefghij'},{code:0,out:'com.example.app|cache|42\n\nDISCOVER_EXIT=0\n'},{code:0,out:''}]);assert(x.events[0][0].includes('扫描完成：1'));
  x=await handler(scan,'sDisc',[{code:0,out:'/data/test/.discover-ui.abcdefghij'},{code:0,out:'permission denied\n\nDISCOVER_EXIT=0\n'},{code:0,out:''}]);assert(x.events[0][0].includes('未确认'));assert(!x.el.innerHTML.includes('data-add'));
  const pl=slice('let plExcLoaded=false',"$('#plExSave').onclick");
  let text={value:'用户编辑'},button={disabled:true},notice=[],plCalls=[];
  let plReply=()=>({code:1,out:''});
  let ctx={PL:'pathlock', $:s=>s==='#plexc'?text:button,execR:async cmd=>{plCalls.push(cmd);return plReply()},toast:(...v)=>notice.push(v)};
  vm.runInNewContext(pl+';globalThis.load=loadPlExc;',ctx);await ctx.load();assert.equal(text.value,'用户编辑');assert(button.disabled);assert(notice.length);
  let finishRead;plReply=()=>new Promise(resolve=>{finishRead=resolve});
  const pendingRead=ctx.load();text.value='读取期间继续编辑';await ctx.load();
  finishRead({code:0,out:'stale.example.app\n'});await pendingRead;
  assert.equal(text.value,'读取期间继续编辑');assert(button.disabled);
  plReply=()=>({code:0,out:'# comment\ncom.example.app\n'});await ctx.load();assert.equal(text.value,'com.example.app\n');assert(!button.disabled);
  assert.deepEqual(plCalls,Array(3).fill('pathlock exclude-show'));
  assert(html.includes('if(!plExcLoaded)'));assert(html.includes("loadPathlock();loadPlExc()"));
  // 进入页面只能读取摘要；手动检查在切走后必须停止，不触发后续任务。
  const schedule=slice('  const APP_JOBS={','  // sessionStorage 的恢复发生在注册之前');
   const dom={'#appsSnapshotInfo':{},'#appsSnapshotTitle':{},'#appsSnapshotCard':{dataset:{}},'#appsStatusRefresh':{}},calls=[];
  const appctx={window:{requestAnimationFrame:fn=>queueMicrotask(fn)},document:{hidden:false,addEventListener(){}},curTab:'apps',MOD:'/module',
   $:s=>dom[s],busy:(_e,fn)=>fn(),toast:msg=>calls.push(msg),sleep:async()=>{},
   execR:async cmd=>{calls.push(cmd);return {code:1,out:''}},
   loadSkipRules:async()=>{calls.push('rules');appctx.curTab='home'},apkRefresh:async()=>calls.push('apk')};
  vm.runInNewContext('(function(){'+schedule+'})()',appctx);
  appctx.window.__tabHooks.apps();await new Promise(r=>setImmediate(r));
  assert.deepEqual(calls,['sh /module/scripts/appstatus_snapshot.sh read']);
  assert(dom['#appsSnapshotInfo'].textContent.includes('状态未知'));
  await dom['#appsStatusRefresh'].onclick({currentTarget:dom['#appsStatusRefresh']});
  assert(calls.includes('rules'));assert(!calls.includes('apk'));assert(calls.some(x=>x.includes('已中断')));
 console.log('apps page safety tests passed');
})().catch(e=>{console.error(e);process.exitCode=1});
