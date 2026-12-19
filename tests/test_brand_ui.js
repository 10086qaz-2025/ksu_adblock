const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
assert.match(html,/data-state="unknown" id="pBrand">系统广告（待确认）<\/button>/,'首页首屏不能把未读取状态显示为关闭');
const first=html.indexOf('async function paintPresetState(){');
const last=html.indexOf('async function runUpdate(',first);
assert(first>=0&&last>first);
const buttons={}; for(const id of ['pLite','pBal','pStrong','pDef','pBrand']){
  const on=new Set();buttons[id]={textContent:id,dataset:{},setAttribute(){},removeAttribute(){},classList:{toggle:(x,b)=>b?on.add(x):on.delete(x),contains:x=>on.has(x),remove:x=>on.delete(x)}};
}
let source='',retry=null;const c=vm.createContext({window:{},$:s=>buttons[s.slice(1)],adb:{sources:async()=>source},
  setTimeout:fn=>(retry=fn,1),clearTimeout:()=>{retry=null},
  BRAND_SOURCES:['xiaomi','huawei','oppo','vivo','samsung'],PRESET_SOURCES:['base'],
  PRESETS:{lite:{on:{}},balance:{on:{}},strong:{on:{}},def:{on:{}}}});
vm.runInContext(html.slice(first,last),c);
(async()=>{
  await c.paintPresetState();assert.equal(c.window.__srcOn,undefined,'empty response must not be cached as disabled');
  assert.match(buttons.pBrand.textContent,/待确认/);assert.equal(typeof retry,'function');
  source='xiaomi|1|小米|100\n';await c.paintPresetState();
  assert.equal(c.window.__srcOn,undefined,'partial brand list must remain unknown');
  source='xiaomi|1|小米|100\nhuawei|0|华为|0\noppo|0|OPPO|0\nvivo|0|vivo|0\nsamsung|0|三星|0\n';await retry();await new Promise(r=>setImmediate(r));
  assert(buttons.pBrand.classList.contains('on'));assert(buttons.pBrand.textContent.startsWith('✓'));
  buttons.pBrand.textContent='pBrand';await c.paintPresetState();
  assert(buttons.pBrand.textContent.startsWith('✓'),'refresh must restore visual check');
  buttons.pBrand.dataset.label='';buttons.pBrand.textContent='处理中…';await c.paintPresetState();
  assert.equal(buttons.pBrand.textContent,'✓ 系统广告（按品牌）','busy text must never become the permanent label');
  delete c.window.__srcOn;
  const pending=[];c.adb.sources=()=>new Promise(resolve=>pending.push(resolve));
  const older=c.paintPresetState(),newer=c.paintPresetState();
  pending[1](source);await newer;
  pending[0](source.replace('xiaomi|1|','xiaomi|0|'));await older;
  assert.equal(buttons.pBrand.dataset.state,'on','older source response must not overwrite newer state');
  delete c.window.__srcOn;const stale=c.paintPresetState();
  c.window.__srcEpoch=(c.window.__srcEpoch||0)+1;
  pending[2](source.replace('xiaomi|1|','xiaomi|0|'));await stale;
  assert.equal(c.window.__srcOn,undefined,'an invalidated in-flight response must not be cached');
  console.log('品牌按钮状态与空响应: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
