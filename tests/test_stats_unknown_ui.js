const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function loadStats(){'),b=html.indexOf('// 数字滚动',a);assert(a>=0&&b>a);
const nodes={};let calls=0,timer,clears=0;
const c=vm.createContext({HOMEK:{st_total:'5',st_today:'unknown',st_skips:'2',st_days:'unknown',st_days_rows:'unknown'},
  $:s=>nodes[s]||(nodes[s]={id:s.slice(1),textContent:'',innerHTML:'old',classList:{add(){}}}),
  countUp:(node,n)=>{node.textContent=n},_numAnim:{},cancelAnimationFrame(){},
  exec:async()=>{calls++;return 'ipt=unknown\nrunning=unknown'},paintStats(){throw Error('unknown must not be rendered as zero')},
  setTimeout:fn=>(timer=fn,1),clearTimeout:()=>{clears++},statsStatusTimer:0,curTab:'apps',document:{hidden:false},__op:null,
  kv:s=>Object.fromEntries(s.split('\n').map(x=>x.split('='))),STS:'stats'});
vm.runInContext(html.slice(a,b),c);
(async()=>{
  await c.loadStats();assert.equal(nodes['#stToday'].textContent,'—');assert.match(nodes['#stNote'].textContent,/无法读取/);assert.equal(nodes['#stBars'].innerHTML,'');assert.equal(calls,0);
  c.HOMEK={st_total:'5',st_today:'1',st_skips:'2',st_days:'2026-01-01:1;',st_days_rows:'1'};c.paintStats=()=>{};
  await c.loadStats();await c.loadStats();assert.equal(clears,2,'repeated renders coalesce status timers');
  await timer();assert.equal(calls,0,'background tab does not query stats status');
  c.curTab='home';await timer();assert.equal(calls,1,'home tab can refresh stats status');
  console.log('stats unknown UI: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
