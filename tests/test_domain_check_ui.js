const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf("$('#bChk').onclick="),b=html.indexOf('\n\nlet APPS=',a);assert(a>=0&&b>a);
const nodes={},messages=[],calls=[];let result={code:0,out:'BLOCKED\n'};
function $(s){return nodes[s]||(nodes[s]={value:'',textContent:'',innerHTML:''})}
const c=vm.createContext({$,SH:'adblock',busy:async(_b,f)=>f(),execR:async cmd=>{calls.push(cmd);return result},
 toast:(s,t)=>messages.push([s,t]),esc:s=>s});
vm.runInContext(html.slice(a,b),c);
(async()=>{
 $('#dom').value='bad;host.example';await $('#bChk').onclick({currentTarget:{}});assert.equal(calls.length,0);assert.equal(messages.at(-1)[1],'warn');
 $('#dom').value='ads.example';await $('#bChk').onclick({currentTarget:{}});assert.match($('#res').innerHTML,/规则文件包含/);assert.match($('#res').innerHTML,/不代表系统实际解析/);
 result={code:1,out:'ALLOWED\n'};await $('#bChk').onclick({currentTarget:{}});assert.match($('#res').textContent,/未知/);
 console.log('domain check UI truthfulness: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
