const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('function syncSuspendUi('),b=html.indexOf('async function suspendStatus()',a);
assert(a>=0&&b>a);
const make=()=>{const nodes={};
  const el=s=>nodes[s]||(nodes[s]={hidden:false,textContent:'',disabled:false,classList:{add(){},remove(){}},
    querySelectorAll:()=>[],dataset:{}});
  const c=vm.createContext({document:{querySelectorAll:()=>[]}});
  c.$=s=>el(s);vm.runInContext(html.slice(a,b),c);return c;};
// 关闭拦截时，即使残留 suspended/paused，也不能显示「立即恢复 / 即将恢复」。
{
  const c=make();
  c.syncSuspendUi({enabled:'0',suspended:'1',paused:'1',mounted:'0',rules:'100',hosts_match:'1'});
  const n=c.$('#suspendNote'),btn=c.$('#bSuspend');
  assert.equal(n.hidden,true,'关闭时不应显示暂停提示');
  assert.match(btn.textContent,/先启用/);assert.equal(btn.disabled,true);
}
// 到期但 suspended 还在 = 恢复未确认，不能写「即将自动恢复」。
{
  const c=make();
  c.syncSuspendUi({enabled:'1',suspended:'1',paused:'1',left:'0',valid:'1'});
  const n=c.$('#suspendNote');
  assert.equal(n.hidden,false);
  assert.match(n.textContent,/尚未确认恢复/);
  assert.doesNotMatch(n.textContent,/即将自动恢复/);
  assert.equal(c.$('#bSuspend').textContent,'立即恢复拦截');
}
// 正常暂停仍显示剩余时间，且未到期时按钮可点。
{
  const c=make();
  c.syncSuspendUi({enabled:'1',suspended:'1',left:'120',valid:'1'});
  assert.match(c.$('#suspendNote').textContent,/2 分钟后自动恢复/);
  assert.equal(c.$('#bSuspend').disabled,false);
}
// 截止时间记录损坏时明确提示，不猜剩余时间。
{
  const c=make();
  c.syncSuspendUi({enabled:'1',suspended:'1',left:'0',valid:'0'});
  assert.match(c.$('#suspendNote').textContent,/暂停记录不完整/);
}
// 未暂停时恢复正常控件状态。
{
  const c=make();
  c.syncSuspendUi({enabled:'1',suspended:'0'});
  assert.equal(c.$('#suspendNote').hidden,true);
  assert.equal(c.$('#bSuspend').textContent,'开始暂停');
  assert.equal(c.$('#bSuspend').disabled,false);
}
console.log('suspend ui state: OK');
