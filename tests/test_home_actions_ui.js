const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf("$('#bReb').onclick="),b=html.indexOf("$('#bRoll').onclick=",a);assert(a>=0&&b>a);
const nodes={},messages=[],calls=[],records=[];let state={code:0,out:'enabled=1'},operation={code:1,out:''};
function $(s){return nodes[s]||(nodes[s]={hidden:true,textContent:''})}
const c=vm.createContext({$,SH:'adblock',MOD:'/module',busy:async(_b,f)=>f(),ask:async()=>true,paint:async()=>{},
  kv:s=>Object.fromEntries(s.split('\n').filter(x=>x.includes('=')).map(x=>x.split('='))),
  execR:async cmd=>{calls.push(cmd);return cmd.includes(' status')?state:operation},refresh:async()=>{},toast:(s,t)=>messages.push([s,t]),
  opRecord:{begin:()=>null,finish:(_t,f,l)=>records.push([f,l]),toast:s=>records.push(['inline',s])}});
vm.runInContext(html.slice(a,b),c);
const click=async id=>$(id).onclick({currentTarget:{}}),reset=()=>{messages.length=0;calls.length=0;records.length=0};
(async()=>{
 state={code:1,out:'enabled=1'};await click('#bMount');assert.equal(calls.length,1);assert.match(messages.at(-1)[0],/状态未知/);
  reset();state={code:0,out:'enabled=1'};operation={code:1,out:'ok'};await click('#bMount');assert.equal(messages.at(-1)[1],'warn');assert.equal($('#hostsStageRow').hidden,false);assert(!calls.includes('adblock stage-hosts'));
  reset();operation={code:0,out:'hosts-staged-for-reboot=1\n'};await click('#bHostsStage');assert.deepEqual(calls,['adblock stage-hosts']);assert.match(messages.at(-1)[0],/当前挂载未改动/);
  reset();operation={code:1,out:'hosts-candidate-pending=1\n'};await click('#bHostsStage');assert.match(messages.at(-1)[0],/等待受支持的开机交付/);
  reset();operation={code:0,out:'hosts-visible-matches=1\nok\n'};await click('#bMount');assert.match(messages.at(-1)[0],/当前进程可见/);assert.equal(messages.at(-1)[1],'warn');
 reset();operation={code:1,out:'挂载归属未知'};await click('#bRepair');assert.match(messages.at(-1)[0],/未完成/);assert.match($('#repairResult').textContent,/挂载归属未知/);assert(calls.includes('adblock repair 2>&1'));
 reset();operation={code:1,out:'修复失败：挂载归属未知，未修改配置或挂载'};await click('#bRepair');assert.match($('#repairResult').textContent,/本次修复没有执行/);assert.match($('#repairResult').textContent,/重启后再次自检/);assert.match($('#log').textContent,/修复失败：挂载归属未知/);assert(records.some(x=>x[0]==='repair'&&x[1]==='attention'));assert(records.some(x=>x[0]==='inline'&&x[1].includes('本次修复没有执行')));
 reset();operation={code:0,out:'repaired=1\nfailed=1\n'};await click('#bRepair');assert.match(messages.at(-1)[0],/未全部完成/);
 reset();operation={code:1,out:'规则已生成\nmount-failed\n'};await click('#bReb');assert.match(messages.at(-1)[0],/未能应用/);assert.equal(messages.at(-1)[1],'warn');assert.match($('#log').textContent,/mount-failed/);
 reset();operation={code:0,out:'apply-deferred\nRules: 100\n'};await click('#bReb');assert.match(messages.at(-1)[0],/延后/);
 reset();operation={code:0,out:''};await click('#bReb');assert.match(messages.at(-1)[0],/结果未知/);
 reset();operation={code:0,out:'Rules: 100\nLive: 100\n'};await click('#bReb');assert.match(messages.at(-1)[0],/请核查/);
 reset();operation={code:0,out:''};await click('#bVerify');assert.match(messages.at(-1)[0],/未完成/);
 console.log('home action failure handling: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
