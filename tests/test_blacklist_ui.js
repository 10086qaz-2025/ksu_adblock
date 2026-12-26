const fs=require('fs'),assert=require('assert/strict'),path=require('path'),vm=require('vm');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
assert(html.includes('blacklist.sh read'));
assert(html.includes('blacklist.sh save'));
assert(html.includes('blacklist.sh append'));
assert(html.includes('BLACKLIST-END'));
assert(html.includes('命令体过大'));
assert(!html.includes(">> ${DATA}/blacklist.txt"));
const start=html.indexOf("$('#otop').addEventListener('click'"),end=html.indexOf("\n$('#oStart').onclick",start);
assert(start>=0&&end>start);
let handler,mode='ok',calls=[],messages=[];
const c=vm.createContext({window:{__blacklistBase:'base'},MOD:'/mock/module',SH:'mock-adblock',
  $:()=>({addEventListener:(_,fn)=>{handler=fn}}),ask:async()=>true,busy:async(_,fn)=>fn(),
  toast:m=>messages.push(m),loadObserve:async()=>{},refresh:async()=>{},
  execR:async cmd=>{calls.push(cmd);if(cmd.includes('append')){if(mode==='appendTimeout')throw Error('timeout');if(mode==='appendFail')return {code:1,out:''};return {code:0,out:''}}
    if(mode==='rebuildTimeout')throw Error('timeout');if(mode==='rebuildFail')return {code:1,out:''};
     if(mode==='staged')return {code:1,out:'hosts-staged-for-reboot=1\nhosts-candidate-pending=1\nmount-failed\n'};
     return {code:0,out:mode==='deferred'?'apply-deferred\nRules: 1':'Rules: 1'};}});
const helpers=html.slice(html.indexOf('function blacklistFeedback('),html.indexOf("\n$('#src').addEventListener"));
vm.runInContext(helpers+'\n'+html.slice(start,end),c);
const click=()=>handler({target:{dataset:{blk:'test.example'}}});
(async()=>{
  mode='appendFail';await click();assert.match(messages.at(-1),/保存失败/);assert.equal(calls.length,1);
  calls=[];mode='appendTimeout';await click();assert.match(messages.at(-1),/结果未知/);assert.equal(c.window.__blacklistBase,null);assert.equal(calls.length,1);
   calls=[];mode='rebuildFail';await click();assert.match(messages.at(-1),/已保存.*没确认/);assert.equal(calls.length,2);
   calls=[];mode='rebuildTimeout';await click();assert.match(messages.at(-1),/已保存.*没收到/);
   calls=[];mode='deferred';await click();assert.match(messages.at(-1),/没有切换/);
   calls=[];mode='staged';await click();assert.match(messages.at(-1),/新规则已备好.*还在用旧规则/);
   calls=[];mode='ok';await click();assert.match(messages.at(-1),/已保存.*重做了/);assert(!messages.at(-1).includes('已生效'));
  console.log('blacklist UI safety checks passed');
})().catch(e=>{console.error(e);process.exitCode=1});
