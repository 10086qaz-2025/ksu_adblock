const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function loadSources(){'),b=html.indexOf('// 以前这段写在 loadSources()',a);assert(a>=0&&b>a);
let resolve;const c=vm.createContext({window:{},sourceReadOnly:()=>{},adb:{sources:()=>new Promise(r=>resolve=r)}});
vm.runInContext(html.slice(a,b),c);
(async()=>{
  const pending=c.loadSources();c.window.__srcReadSeq++;resolve('');await assert.rejects(pending,/状态已变化/);
  const x=html.indexOf('function bindFold('),y=html.indexOf("bindFold('#srcToggle'",x);assert(x>=0&&y>x);
  let calls=0;const btn={dataset:{},textContent:'展开规则源列表'},body={hidden:true};
  const f=vm.createContext({$:s=>s==='#srcToggle'?btn:s==='#srcBody'?body:null,
    loadSources:()=>{calls++;return calls===1?Promise.reject(Error('read failed')):Promise.resolve()}});
  vm.runInContext(html.slice(x,y)+"\nbindFold('#srcToggle','#srcBody',()=>loadSources());",f);
  btn.onclick();for(let i=0;i<4;i++)await Promise.resolve();btn.onclick();btn.onclick();for(let i=0;i<4;i++)await Promise.resolve();
  assert.equal(calls,2,'来源读取失败后收起再展开可以重试');
  console.log('stale source and fold retry: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
