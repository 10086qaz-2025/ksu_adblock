const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
assert.match(html,/data-state="unknown" id="pBrand">系统广告（待确认）<\/button>/,'首页首屏不能把未读取状态显示为关闭');
const first=html.indexOf('async function paintPresetState(){');
const last=html.indexOf('function updateResultMessage(',first);
assert(first>=0&&last>first);
const buttons={}; for(const id of ['pLite','pBal','pStrong','pDef','pBrand']){
  const on=new Set();buttons[id]={textContent:id,dataset:{},setAttribute(){},removeAttribute(){},classList:{toggle:(x,b)=>b?on.add(x):on.delete(x),contains:x=>on.has(x),remove:x=>on.delete(x)}};
}
let source='',brand='xiaomi',retry=null;const c=vm.createContext({window:{},$:s=>buttons[s.slice(1)],adb:{sources:async()=>source,brand:async()=>brand},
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
  // 冷启动：其他品牌开启不能使本机品牌按钮亮起；不能修改任何源。
  c.window.__srcEpoch=0;c.adb.sources=async()=>source.replace('xiaomi|1|','xiaomi|0|').replace('huawei|0|','huawei|1|');
  await c.paintPresetState();
  assert.equal(buttons.pBrand.dataset.state,'off');
  assert.equal(buttons.pBrand.classList.contains('on'),false);
  brand='huawei';await c.paintPresetState();
  assert.equal(buttons.pBrand.dataset.state,'on');
  // 空结果、未知品牌及异常都必须显示未知，而不是关闭。
  for(const value of ['', 'unknown']){
    brand=value;await c.paintPresetState();
    assert.equal(buttons.pBrand.dataset.state,'unknown');
    assert.match(buttons.pBrand.textContent,/待确认/);
  }
  c.adb.brand=async()=>{throw new Error('bridge failed')};await c.paintPresetState();
  assert.equal(buttons.pBrand.dataset.state,'unknown');
  // 较旧的品牌读取不得覆盖较新的结果，失效的读取也不得写状态。
  const brands=[];c.adb.brand=()=>new Promise(resolve=>brands.push(resolve));
  const oldBrand=c.paintPresetState(),newBrand=c.paintPresetState();
  brands[1]('huawei');await newBrand;brands[0]('xiaomi');await oldBrand;
  assert.equal(buttons.pBrand.dataset.state,'on');
  const invalidBrand=c.paintPresetState();c.window.__srcEpoch++;
  brands[2]('xiaomi');await invalidBrand;
  assert.equal(buttons.pBrand.dataset.state,'on');
  console.log('品牌按钮状态与空响应: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
