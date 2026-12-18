const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
const first=html.indexOf('async function paintPresetState(){');
const last=html.indexOf('async function runUpdate(',first);
assert(first>=0&&last>first);
const buttons={}; for(const id of ['pLite','pBal','pStrong','pDef','pBrand']){
  const on=new Set();buttons[id]={textContent:id,dataset:{},classList:{toggle:(x,b)=>b?on.add(x):on.delete(x),contains:x=>on.has(x)}};
}
let source='';const c=vm.createContext({window:{},$:s=>buttons[s.slice(1)],adb:{sources:async()=>source},
  BRAND_SOURCES:['xiaomi','huawei','oppo','vivo','samsung'],PRESET_SOURCES:['base'],
  PRESETS:{lite:{on:{}},balance:{on:{}},strong:{on:{}},def:{on:{}}}});
vm.runInContext(html.slice(first,last),c);
(async()=>{
  await c.paintPresetState();assert.equal(c.window.__srcOn,undefined,'empty response must not be cached as disabled');
  source='xiaomi|1|小米|100\n';await c.paintPresetState();
  assert(buttons.pBrand.classList.contains('on'));assert(buttons.pBrand.textContent.startsWith('✓'));
  buttons.pBrand.textContent='pBrand';await c.paintPresetState();
  assert(buttons.pBrand.textContent.startsWith('✓'),'refresh must restore visual check');
  console.log('品牌按钮状态与空响应: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
