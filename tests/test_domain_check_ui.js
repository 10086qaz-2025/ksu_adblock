const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf("$('#bChk').onclick="),b=html.indexOf('\n\nlet APPS=',a);assert(a>=0&&b>a);
const nodes={},messages=[],calls=[];
let result={code:0,out:'domain_check=v1\nblacklist=yes\ngenerated=blocked\nlive=absent\nend=1\n'};
let owner={code:0,out:'domain=ads.example\nowner=腾讯 广告\n'};
function $(s){return nodes[s]||(nodes[s]={value:'',textContent:'',innerHTML:''})}
const c=vm.createContext({$,window:{},SH:'adblock',busy:async(_b,f)=>f(),execR:async cmd=>{calls.push(cmd);return cmd.includes(' owner ')?owner:result},
 toast:(s,t)=>messages.push([s,t]),esc:s=>s});
vm.runInContext(html.slice(a,b),c);
(async()=>{
 $('#dom').value='bad;host.example';await $('#bChk').onclick({currentTarget:{}});assert.equal(calls.length,0);assert.equal(messages.at(-1)[1],'warn');
  $('#dom').value='ads.example';await $('#bChk').onclick({currentTarget:{}});assert.deepEqual(calls,['adblock check-status ads.example','adblock owner ads.example']);assert.match($('#res').textContent,/生成的规则：有拦截条目/);assert.match($('#res').textContent,/手机当前规则：没找到拦截条目/);assert.match($('#res').textContent,/不用重新下载/);assert.match($('#res').textContent,/归属：腾讯 广告/);
  result.out=result.out.replace('generated=blocked','generated=absent');await $('#bChk').onclick({currentTarget:{}});assert.match($('#res').textContent,/先检查有没有白名单放行/);
  result={code:0,out:result.out.replace('end=1','')};await $('#bChk').onclick({currentTarget:{}});assert.match($('#res').textContent,/没查到规则状态/);
 console.log('domain check UI truthfulness: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
