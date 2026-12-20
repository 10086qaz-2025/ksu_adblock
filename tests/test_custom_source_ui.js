const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('async function removeCustomSource('),end=html.indexOf("$('#sWl').onclick=",start);
assert(start>=0&&end>start);
const nodes={},messages=[],calls=[];let mode='';
function $(s){return nodes[s]||(nodes[s]={value:'',textContent:''})}
const c=vm.createContext({$,SH:'sh adblock',busy:async(_b,fn)=>fn(),sourceMutation:fn=>fn(),b64:s=>Buffer.from(s).toString('base64'),
  kv:s=>Object.fromEntries(s.split('\n').filter(l=>l.includes('=')).map(l=>{let i=l.indexOf('=');return [l.slice(0,i),l.slice(i+1)]})),
  toast:(s,t)=>messages.push([s,t]),refresh:async()=>{},loadSources:async()=>{if(mode==='listfail')throw new Error('refresh failed')},focusRow:()=>{},
  execR:async cmd=>{calls.push(cmd);
    if(cmd.includes('custom_del'))return {code:0,out:mode==='missing'?'status=none':'status=deleted'};
    if(cmd.endsWith(' rebuild'))return mode==='rebuildfail'?{code:1,out:'mount-failed'}:{code:0,out:mode==='deferred'?'apply-deferred\nRules: 4':'Rules: 4'};
    if(cmd.includes('custom_add'))return {code:0,out:'status=added\nid=custom_0123\nname=example'};
    if(cmd.includes(' fetch '))return mode==='fetchfail'?{code:1,out:'mount-failed'}:{code:0,out:mode==='deferred'?'apply-deferred\nDONE':'当前规则数：4\nDONE'};
    throw new Error(cmd);
  }});
vm.runInContext(html.slice(start,end),c);
const reset=m=>{mode=m;messages.length=0;calls.length=0;$('#cname').value='example';$('#curl').value='https://example.test/list';};
(async()=>{
  reset('missing');await c.removeCustomSource('abc');assert.equal(calls.length,1);assert.match(messages[0][0],/未确认/);
  reset('rebuildfail');await c.removeCustomSource('abc');assert.match(messages.at(-1)[0],/未完成/);assert.equal(messages.at(-1)[1],'warn');
  reset('deferred');await c.removeCustomSource('abc');assert.match(messages.at(-1)[0],/生效待确认/);
  reset('fetchfail');await $('#cAdd').onclick({currentTarget:{}});assert.match($('#cstat').textContent,/未完成/);assert.equal(messages.at(-1)[1],'warn');
  reset('listfail');await $('#cAdd').onclick({currentTarget:{}});assert(!calls.some(c=>c.includes(' fetch ')));assert.match(messages.at(-1)[0],/源已添加.*尚未开始下载/);
  reset('deferred');await $('#cAdd').onclick({currentTarget:{}});assert.match($('#cstat').textContent,/生效待确认/);assert.equal(messages.at(-1)[1],'warn');
  reset('ok');await $('#cAdd').onclick({currentTarget:{}});assert.match($('#cstat').textContent,/实际生效状态请核查/);
  console.log('custom source UI failure handling: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
