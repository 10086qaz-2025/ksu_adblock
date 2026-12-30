// 应用列表同步的健壮性：管理器返回数组 / pm 混入提示行时仍能同步；失败给出原因；同步中再次点击会排队重试。
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('let APPS=[],APPS_LOADED=false'),b=html.indexOf('// 「应用排除」',a);assert(a>=0&&b>a);
const nodes={};
function $(s){return nodes[s]||(nodes[s]={value:'',disabled:true,innerHTML:'',textContent:'',classList:{add(){},remove(){}},addEventListener(){}})}
const messages=[];
let listMode='array',pmCode=0,pmOut='',pmDelay=null;
const c=vm.createContext({$,console,Set,JSON,Object,Array,Promise,setTimeout,clearTimeout,
  localStorage:{getItem(){return''},setItem(){}},
  DATA:'/data',MOD:'/mod',SH:'sh',LS:'learn',
  exec(){return Promise.resolve('')},
  execR:async cmd=>{
    if(/pm list packages/.test(cmd)){
      if(pmDelay)await pmDelay;
      return {code:pmCode,out:pmOut};
    }
    if(/excluded_apps\.txt|monitor_apps\.txt|skip_apps\.txt/.test(cmd))return {code:0,out:''};
    return {code:0,out:''};
  },
  ksu:{
    listPackages(kind){
      if(listMode==='array')return kind==='system'?['android']:['pkg.arr'];
      if(listMode==='json')return JSON.stringify(kind==='system'?['android']:['pkg.arr']);
      throw Error('offline');
    },
    getPackagesInfo(){return '[]'}
  },
  tick:()=>Promise.resolve(),sleep:()=>Promise.resolve(),esc:x=>x,
  document:{querySelector(){return null},querySelectorAll(){return []}},
  renderCands(){},toast(m){messages.push(m)},busy:(_b,f)=>f(),b64:x=>x,
  adb:{status:async()=>''},refresh:async()=>{},ask:async()=>true
});
vm.runInContext(html.slice(a,b),c);
const run=(f)=>vm.runInContext(f,c);
(async()=>{
  // 1) 管理器直接返回数组
  listMode='array';await run('loadApps(true)');
  assert.equal($('#sApps').disabled,false,'array return enables save');
  assert.match($('#apps').innerHTML,/pkg\.arr/);

  // 2) JSON 字符串返回
  listMode='json';pmCode=1;await run('loadApps(true)');
  assert.equal($('#sApps').disabled,false,'json return enables save');

  // 3) 桥失败 + pm 输出混入警告行（只取 package: 行）
  listMode='offline';pmCode=0;pmOut='WARNING: 某些提示\npackage:com.example.one\n\npackage:com.example.two\n';
  await run('loadApps(true)');
  assert.equal($('#sApps').disabled,false,'warning lines in pm output do not fail sync');
  assert.match($('#apps').innerHTML,/com\.example\.one/);
  assert.match($('#apps').innerHTML,/com\.example\.two/);

  // 4) 彻底失败时返回具体原因
  pmCode=1;pmOut='';messages.length=0;
  await run('loadApps(true)');
  assert.equal($('#sApps').disabled,true,'failed sync blocks save');
  assert(messages.some(m=>/同步应用列表失败/.test(m)&&/包查询失败/.test(m)),JSON.stringify(messages));

  // 5) 同步中再次点击：不丢弃，当前结束后自动重试一次
  listMode='offline';pmCode=0;pmOut='package:com.retry.one\n';pmDelay=null;
  let release;pmDelay=new Promise(r=>{release=r});
  const first=run('loadApps(true)');
  await run('loadApps(true)'); // 第二次点击（不应丢弃）
  release();pmDelay=null;pmCode=0;pmOut='package:com.retry.one\npackage:com.retry.two\n';
  await first;
  await new Promise(r=>setTimeout(r,50));
  assert.match($('#apps').innerHTML,/com\.retry\.two/,'queued forced sync must run after current finishes');
  console.log('app sync recovery: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
