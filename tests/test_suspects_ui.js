// 疑似域名列表：只渲染未命中规则的域名；用户确认后才拉黑，不自动添加。
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function loadSuspects()'),b=html.indexOf('$(\'#osusp\').addEventListener(\'click\'',a);
assert(a>=0&&b>a,'loadSuspects block missing');
const nodes={},messages=[],calls=[];let execResult={code:0,out:''};
function $(s){return nodes[s]||(nodes[s]={innerHTML:'',textContent:''})}
const c=vm.createContext({$,window:{},SH:'adblock',MOD:'/module',
  esc:s=>s,busy:async(_b,f)=>f(),ask:async()=>true,toast:(s,t)=>messages.push([s,t]),
  applyBlacklistRules:async()=>{calls.push('rebuild')},loadObserve:async()=>{},
  execR:async cmd=>{calls.push(cmd);return execResult}});
vm.runInContext(html.slice(a,b),c);
(async()=>{
  execResult={code:0,out:''};
  await c.loadSuspects();
  assert.match(nodes['#osusp'].innerHTML,/暂无疑似域名/);
  execResult={code:0,out:'a.example|0|3|腾讯 广告\nb.example|1|2|unknown\nc.example|0|1|unknown\n'};
  calls.length=0;
  await c.loadSuspects();
  const out=nodes['#osusp'].innerHTML;
  assert.match(out,/a\.example/);assert.match(out,/腾讯 广告/);
  assert.doesNotMatch(out,/b\.example/);
  assert.match(out,/c\.example/);
  assert.match(out,/data-suspblk="a\.example"/);
  assert.match(out,/未识别/);
  // 只读失败不影响其它列表
  execResult={code:1,out:''};
  await c.loadSuspects();
  assert.match(nodes['#osusp'].innerHTML,/读取失败/);
  console.log('suspects UI safety: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
