const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const preset=html.slice(html.indexOf('const PRESET_SOURCES='),html.indexOf('async function applyBrand('));
const source=html.slice(html.indexOf("$('#src').addEventListener('change'"),html.indexOf("$('#tEn').addEventListener('change'"));
assert(preset.includes('async function applyPreset')&&source.includes('sourceSaved'));
let result,handler,messages=[];
const context=vm.createContext({
  window:{__sourceLive:{}},sourceCanWrite:()=>true,$:()=>({addEventListener:(_event,fn)=>{handler=fn}}),SH:'adblock',SRC:{},__toastSeq:0,
  ask:async()=>true,chooseUpdateMode:async()=>null,busy:async(_b,f)=>f(),
  adb:{sources:async()=>`awavenue|1|x|1\nling10007|1|x|1`,sourceSet:async()=>{}},
  execR:async()=>{if(result instanceof Error)throw result;return result},
  toast:(text,tone)=>messages.push({text,tone}),refresh:async()=>{},loadSources:async()=>{},
  pillOn:()=>{},pillOff:()=>{},paint:async()=>{},runUpdate:async()=>{throw Error('unexpected update')}
});
vm.runInContext(preset+'\n'+source,context);
async function run(kind,r){
  result=r;messages=[];
  if(kind==='preset')await context.applyPreset('lite',{classList:{contains:()=>false}});
  else await handler({target:{dataset:{id:'example',c:kind==='fetch'?'0':'1'},checked:true}});
  assert(messages.length,'no feedback');return messages.at(-1);
}
(async()=>{
  for(const kind of ['preset','rebuild','fetch']){
    for(const r of [{code:0,out:''},{code:0,out:'other output'},{code:0,out:'✗ error'}, {code:1,out:'Rules: 42'},new Error('timeout')]){
      const m=await run(kind,r);assert.equal(m.tone,'warn');assert.match(m.text,/未确认|未知/);assert.doesNotMatch(m.text,/已生成|已就绪/);
    }
    let m=await run(kind,{code:0,out:'apply-deferred'});assert.equal(m.tone,'warn');assert.match(m.text,/延后/);assert.doesNotMatch(m.text,/已生成|已就绪/);
    m=await run(kind,{code:0,out:kind==='fetch'?'当前规则数：42':'Rules: 42'});assert.match(m.text,/生成/);assert.match(m.text,/核查|确认/);
  }
  console.log('preset and source rebuild UI: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
