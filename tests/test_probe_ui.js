const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf("$('#bProbe').onclick="),b=html.indexOf("bindFold('#exToggle'",a);assert(a>=0&&b>a);
const nodes={},messages=[];let response={code:1,out:''};
function $(s){return nodes[s]||(nodes[s]={textContent:'',hidden:true})}
const c=vm.createContext({$,SH:'adblock',busy:async(_b,f)=>f(),execR:async()=>response,toast:(s,t)=>messages.push([s,t])});
vm.runInContext(html.slice(a,b),c);
(async()=>{
 await $('#bProbe').onclick({currentTarget:{}});assert.match(messages.at(-1)[0],/未完成/);
 response={code:0,out:'已记住最快的线路\n'};await $('#bProbe').onclick({currentTarget:{}});assert.match(messages.at(-1)[0],/未完成/);
 response={code:0,out:'已记住最快的线路\nDONE\n'};await $('#bProbe').onclick({currentTarget:{}});assert.equal(messages.at(-1)[1],'ok');
 console.log('probe UI failure handling: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
