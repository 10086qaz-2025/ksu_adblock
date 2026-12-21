const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('async function sysStatus(){'),end=html.indexOf("$('#sysOff').onclick",start);
assert(start>=0&&end>start);
const nodes={};
function $(id){return nodes[id]||(nodes[id]={textContent:'',attrs:{},classes:new Set(),classList:{toggle(k,v){if(v)nodes[id].classes.add(k);else nodes[id].classes.delete(k)}},setAttribute(k,v){this.attrs[k]=v},removeAttribute(k){delete this.attrs[k]}})}
let output='';
const c=vm.createContext({$,SY:'sys',execR:async()=>({code:0,out:output}),kv:s=>Object.fromEntries(s.split('\n').filter(Boolean).map(x=>x.split('=')))});
vm.runInContext(html.slice(start,end),c);
(async()=>{
 for(const [present,disabled,unknown,off,on] of [[5,5,0,true,false],[5,0,0,false,true],[5,2,0,false,false],[5,0,1,false,false],[0,0,0,false,false]]){
  output=`miui=1\nxsof_present=${present}\nxsof_disabled=${disabled}\nxsof_unknown=${unknown}`;
  await c.sysStatus();assert.equal($('#xsofOff').classes.has('on'),off);assert.equal($('#xsofOn').classes.has('on'),on);
 }
 console.log('XSOF 状态高亮及未知状态: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
