const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const between=(a,b)=>{const x=html.indexOf(a),y=html.indexOf(b,x);assert(x>=0&&y>x);return html.slice(x,y)};
let now=1000000,stored=null,calls=0,pending=[];
class Clock extends Date{static now(){return now}}
const input={disabled:false},btn={dataset:{},textContent:'展开规则源列表'},body={hidden:true},stat={textContent:''};
const src={innerHTML:'',querySelectorAll:s=>s==='input,button'?[input]:[]};
const elements={'#src':src,'#srcstat':stat,'#srcToggle':btn,'#srcBody':body};
const c=vm.createContext({window:{__tabHooks:{}},$:s=>elements[s]||null,Date:Clock,Set,Number,JSON,Promise,
  SRC:{builtin:'内置'},SRCDESC:{},localStorage:{getItem:()=>stored,setItem:(_k,v)=>stored=v},
  adb:{sources:()=>{calls++;return new Promise((resolve,reject)=>pending.push({resolve,reject}))}},
  esc:String,hostOf:String,ub64:String,paintPresetState:async()=>{},invalidateSourceState:()=>{delete c.window.__srcOn;delete c.window.__sourceLive},
});
vm.runInContext(between('function sourceReadOnly(','// 以前这段写在 loadSources()')+'\n'+between('function bindFold(',"bindFold('#srcToggle'")+'\n'+between('  let sourcesLoading=null;','  window.__tabHooks.home=')+"\nbindFold('#srcToggle','#srcBody',()=>window.__tabHooks.rules(),true);",c);
const tick=()=>new Promise(resolve=>setImmediate(resolve));
(async()=>{
  const sync=c.syncSources();pending.shift().resolve('builtin|1|内置|12');await sync;
  const live=c.window.__sourceLive;btn.onclick();await tick();
  assert.equal(calls,1,'收起时手动同步后首次展开不应再抓取');assert.equal(c.window.__sourceLive,live,'首次展开保留已同步的可操作列表');assert(!/只读/.test(stat.textContent));
  btn.onclick();now+=300001;input.disabled=false;btn.onclick();await tick();
  assert.equal(calls,2,'实时状态过期后展开必须同步');assert.equal(c.window.__sourceLive,undefined);assert(input.disabled,'过期后旧控件立即禁用');
  pending.shift().resolve('builtin|0|内置|3');await tick();assert(c.window.__sourceLive);
  delete c.window.__sourceLive;c.window.__srcOn={builtin:true};c.window.__cline={secret:'private'};
  btn.onclick();btn.onclick();await tick();assert.equal(calls,2,'新鲜缓存可用于只读预览');assert.equal(c.window.__sourceLive,undefined);assert.equal(c.window.__srcOn,undefined);assert.equal(c.window.__cline,undefined);assert.match(stat.textContent,/只读/);assert.match(src.innerHTML,/disabled/);
  console.log('source actual hook and fold: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
