// Execute the actual WebUI import handler with a mocked package list and no phone access.
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const el={'#jtjDo':{},'#jtjIn':{value:''},'#jtjBox':{dataset:{mode:'jtj'}},'#jtjOut':{hidden:true,textContent:''}};
let saved=[],packages='';
const c=vm.createContext({console,Array,Object,Set,String,JSON,$:id=>el[id],busy:(_b,f)=>f(),toast(){},
  exec:async()=>packages,askText:async()=> '规则',saveRuleSet:async(lines,src)=>saved.push({lines,src})});
let a=html.indexOf('function json5ish('),b=html.indexOf("$('#jtjDo').onclick=",a);
assert(a>=0&&b>a);vm.runInContext(html.slice(a,b),c);
a=b;b=html.indexOf('// ---- 无障碍跳过 APK ----',a);assert(b>a);vm.runInContext(html.slice(a,b),c);
(async()=>{
  const sample=process.env.JTJ_SAMPLE?fs.readFileSync(process.env.JTJ_SAMPLE,'utf8'):
    JSON.stringify([{'1174097286':{popup_rules:[{id:'开屏广告',action:'跳过'}]}}]);
  packages='package:com.jingdong.app.mall uid:10123\npackage:com.ct.client uid:10124\n';
  el['#jtjIn'].value=sample;await el['#jtjDo'].onclick({currentTarget:{}});
  assert.equal(saved.length,1);
  assert(saved[0].lines.includes('#PAIRv1|com.jingdong.app.mall|开屏广告|跳过'));
  assert(!saved[0].lines.includes('com.jingdong.app.mall|跳过'));
  saved=[];
  packages='package:com.jingdong.app.mall uid:10123\npackage:com.other.app uid:1174097286\n';
  el['#jtjIn'].value=JSON.stringify([{'1174097286':{popup_rules:[{id:'开屏广告',action:'跳过'}]}}]);
  await el['#jtjDo'].onclick({currentTarget:{}});
  assert.equal(saved.length,0,'ambiguous UID/hash must be rejected');
  saved=[];packages='';
  el['#jtjIn'].value=JSON.stringify([{'com.example.app':{keywords:['跳过广告'],popup_rules:[
    {id:'iv_ad',action:'iv_close'}, {id:'授权提示',action:'拒绝'},
    {id:'广告',action:'=跳过广告'}, {id:'开屏广告',action:'跳过'},
    {id:'广告',action:'跳过广告'}]}}]);
  await el['#jtjDo'].onclick({currentTarget:{}});
  assert.equal(saved.length,1);
  assert.deepEqual(Array.from(saved[0].lines).sort(),[
    '#PAIRv1|com.example.app|@iv_ad|@iv_close',
    '#PAIRv1|com.example.app|广告|跳过广告',
    '#PAIRv1|com.example.app|开屏广告|跳过',
    'com.example.app|跳过广告'].sort());
  // 授权提示带危险词、其余成对规则可保留；重复的一条由去重处理。
  assert.match(el['#jtjOut'].textContent,/1 条动作无法安全转换/);
  saved=[];
  el['#jtjIn'].value=JSON.stringify([
    {'com.example.app':{popup_rules:[{id:'开屏广告',action:'跳过',times:0}]}},
    {'com.other.app':{unite_popup_rules:true,popup_rules:[{id:'开屏广告',action:'跳过'}]}},
    {'com.disabled.app':{ltt_service:false,popup_rules:[{id:'开屏广告',action:'跳过'}]}}
  ]);
  await el['#jtjDo'].onclick({currentTarget:{}});
  assert.equal(saved.length,0,'disabled, counted and unified actions must not become active');
  console.log('李跳跳配对导入与映射歧义: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
