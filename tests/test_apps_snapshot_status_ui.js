const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('  async function showAppsSnapshot(){'),b=html.indexOf('\n  const scheduleApps=',a);
assert(a>=0&&b>a);
const elements={appsSnapshotInfo:{},appsSnapshotTitle:{},appsSnapshotCard:{dataset:{}}};
let response;
const ctx=vm.createContext({MOD:'/module',$:s=>elements[s.slice(1)],execR:async()=>response,Date,Number,Object,String,Error,appsPreviewBusy:false});
vm.runInContext(html.slice(a,b),ctx);
const make=overrides=>{const v={freshness:'fresh',appstatus_snapshot:'v1',time:String(Math.floor(Date.now()/1000)),boot:'abc',learn_auto:'1',splash_enabled:'0',splash_legacy:'0',splash_registered:'3',splash_skipped:'0',skip_state:'on',skip_mode:'independent',splash_chattr:'unknown',other:'unknown',end:'1',...overrides};return Object.entries(v).map(([k,v])=>k+'='+v).join('\n')};
(async()=>{
 response={code:0,out:make()};await ctx.showAppsSnapshot();assert.equal(elements.appsSnapshotCard.dataset.state,'preview');assert.match(elements.appsSnapshotInfo.textContent,/其他状态未知/);
  response.out=make({learn_auto:'unknown'});await ctx.showAppsSnapshot();assert.equal(elements.appsSnapshotCard.dataset.state,'unknown');assert.match(elements.appsSnapshotTitle.textContent,/还没查到/);assert.match(elements.appsSnapshotInfo.textContent,/自动学习 未知/);
 response={code:0,out:make({freshness:'stale'})};await ctx.showAppsSnapshot();assert.equal(elements.appsSnapshotCard.dataset.state,'unknown');assert.match(elements.appsSnapshotTitle.textContent,/已过期/);assert.match(elements.appsSnapshotInfo.textContent,/仅供预览/);
  for(const r of [{code:1,out:make()},{code:0,out:'broken'}]){response=r;await ctx.showAppsSnapshot();assert.equal(elements.appsSnapshotCard.dataset.state,'unknown');assert.match(elements.appsSnapshotTitle.textContent,/没有可用/);assert.match(elements.appsSnapshotInfo.textContent,/检查应用功能/)}
 assert.match(html,/id="appsStatusRefresh"/);console.log('apps snapshot status UI: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
