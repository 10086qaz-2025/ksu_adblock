const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function genReport(share){'),b=html.indexOf("$('#bShare').onclick",a);assert(a>=0&&b>a);
let result;const box={textContent:'',innerHTML:''},messages=[];
const c=vm.createContext({MOD:'/module',$:()=>box,execR:async()=>{if(result instanceof Error)throw result;return result},esc:s=>s,toast:(...x)=>messages.push(x)});
vm.runInContext(html.slice(a,b),c);
(async()=>{
  result={code:1,out:'/fake/report.txt\nsize=2KB'};await c.genReport(false);assert.match(box.textContent,/失败/);assert(!box.innerHTML.includes('/fake'));
  result=new Error('timeout');await c.genReport(false);assert.match(box.textContent,/结果未知/);
  result={code:0,out:'/sdcard/Download/report.txt\nsize=2KB'};await c.genReport(false);assert.match(box.innerHTML,/report\.txt/);
  result={code:0,out:'/sdcard/Download/report.txt\nsize=2KB\nshare=ok'};await c.genReport(true);assert.match(box.innerHTML,/调起分享面板/);
  console.log('feedback UI result: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
