const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
assert(!html.includes('data-src="gkd"'),'不能保留 GKD 新增入口');
assert(!/id="src(?:Dd|Btn|Menu)"/.test(html),'不再显示来源下拉');
const dom={'#srcSwitch':{},'#srcHint':{},'#ruleList':{innerHTML:''}};
const c=vm.createContext({$:s=>dom[s],esc:s=>String(s)});
vm.runInContext("let CURSRC='jtj';let RULESET=[];",c);
const a=html.indexOf('function rulesRender(){'),b=html.indexOf("bindFold('#fdToggle'",a);
assert(a>=0&&b>a);vm.runInContext(html.slice(a,b),c);
vm.runInContext("RULESET=[{id:'r1',name:'历史规则',src:'gkd',on:false,n:3},{id:'r2',name:'保留',src:'jtj',on:true,n:2}];rulesRender()",c);
assert(dom['#ruleList'].innerHTML.includes('历史规则（仅可停用或删除）'));
assert(!/GKD/i.test(dom['#ruleList'].innerHTML),'历史规则管理不再展示该功能名');
const old=dom['#ruleList'].innerHTML.split('data-rid="r2"')[0];
assert(!old.includes('data-act="toggle"'),'已关闭历史 GKD 不可重新启用');
assert(old.includes('data-act="del"'),'历史规则可删除');
assert(!old.includes('class="rname"'),'历史规则不可改名');
assert.equal(dom['#srcSwitch'].hidden,true);
vm.runInContext("CURSRC='gkd';rulesRender()",c);
assert.equal(dom['#srcSwitch'].hidden,false,'旧来源可直接切换');
vm.runInContext("CURSRC='';rulesRender()",c);
assert.equal(dom['#srcSwitch'].hidden,false,'首次使用可直接切换');
async function testSwitch(){
  const classes=new Set(),commands=[];
  const button={classList:{contains:x=>classes.has(x),add:x=>classes.add(x),remove:x=>classes.delete(x)}};
  const ctx=vm.createContext({$:()=>button,SR:'skiprules',exec:async cmd=>(commands.push(cmd),'ok'),
    pillOn(){},pillOff(){},paint:async()=>{},rulesRender(){},rulesLoad:async()=>{},skipStatus:async()=>{},apkRefresh:async()=>{},toast(){}});
  vm.runInContext("let CURSRC='gkd'",ctx);
  const start=html.indexOf('// 固定来源：仅在旧配置'),end=html.indexOf('// 列表里的开关 / 删除',start);
  assert(start>=0&&end>start);vm.runInContext(html.slice(start,end),ctx);
  await button.onclick();
  assert.deepEqual(commands,['skiprules src jtj']);
  assert.equal(vm.runInContext('CURSRC',ctx),'jtj');
  assert.equal(button.textContent,'切换到李跳跳');
}
testSwitch().then(()=>console.log('固定来源切换与历史规则保护: OK')).catch(e=>{console.error(e);process.exitCode=1});
