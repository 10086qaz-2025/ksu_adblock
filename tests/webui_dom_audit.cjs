// Full-document WebUI smoke audit. Requires jsdom 26 on NODE_PATH.
// The bridge records commands and never executes a shell or touches a device.
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const {JSDOM,VirtualConsole}=require('jsdom');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const attached=new WeakMap(),errors=[],calls=[];
const vc=new VirtualConsole();vc.on('jsdomError',err=>errors.push(err.message));
const dom=new JSDOM(html,{url:'https://module.invalid/',runScripts:'dangerously',pretendToBeVisual:true,virtualConsole:vc,
  beforeParse(w){
    const orig=w.EventTarget.prototype.addEventListener;
    w.EventTarget.prototype.addEventListener=function(type,fn,options){
      if(!attached.has(this))attached.set(this,new Set());
      attached.get(this).add(type);return orig.call(this,type,fn,options);
    };
    w.scrollTo=()=>{};w.HTMLElement.prototype.scrollIntoView=()=>{};
    w.matchMedia=()=>({matches:true,addListener(){},addEventListener(){}});
    w.fetch=async()=>{throw Error('Network disabled in WebUI smoke audit')};
    w.ksu={exec(cmd,options,callback){
      calls.push(cmd);
      let code=1,out='';
      if(/adblock\.sh sources$/.test(cmd)){code=0;out='builtin|1|基础规则|12\nfixture|0|测试来源|0\n'}
      else if(/adblock\.sh suspend-status$/.test(cmd)){code=0;out='suspended=1\nleft=900\nvalid=1\n'}
      else if(/adblock\.sh check-status fixture\.example$/.test(cmd)){code=0;out='domain_check=v1\nblacklist=yes\ngenerated=blocked\nlive=absent\nend=1\n'}
      else if(/verify\.sh$/.test(cmd)){code=0;out='结果：正常 1 项\n'}
      else if(/firewall_managed\.sh (enable|disable)$/.test(cmd)){code=0;out='queued\n'}
      else if(/firewall_managed\.sh status$/.test(cmd)){code=0;out='desired=off\nipv4=unregistered\nipv6=unregistered\n'}
      else if(/learn\.sh status$/.test(cmd)){code=0;out='auto=0\nmonitored=0\nlearned=0\n'}
      else if(/skip_control\.sh status$/.test(cmd)){code=0;out='state=on\nmode=independent\n'}
      w.queueMicrotask(()=>{if(typeof w[callback]==='function')w[callback](code,out)});
    },listPackages(){return '[]'}};
  }});
const {window:w}=dom,{document:d}=w;
const sleep=(ms)=>new Promise(r=>setTimeout(r,ms));
function wiring(el,event){
  if(typeof el['on'+event]==='function'||attached.get(el)?.has(event))return 'direct';
  for(let p=el.parentElement;p&&p!==d.body;p=p.parentElement)
    if(typeof p['on'+event]==='function'||attached.get(p)?.has(event))return 'delegated';
  return 'none';
}
(async()=>{
  const results=[];
  const pages=['home','rules','apps','lists'];
  for(const name of pages){
    const tab=d.querySelector(`#tabbar [data-tab="${name}"]`);
    assert(tab,`missing tab ${name}`);tab.click();await sleep(110);
    const page=d.querySelector(`#tab-${name}`);assert(page.classList.contains('active'),name);
    for(const el of page.querySelectorAll('button,input[type=checkbox],input[type=range],input[type=file],select')){
      const event=el.matches('button')?'click':'change';
      let bound=wiring(el,event);
      if(bound==='none'&&el.matches('input[type=range],input[type=text]'))bound=wiring(el,'input');
      const nameOrText=el.id||el.textContent.trim()||[...el.attributes].find(a=>a.name.startsWith('data-'))?.value||el.className;
      results.push({page:name,control:nameOrText,event,bound});
    }
  }
  const exercised=[];
  async function open(name){d.querySelector(`#tabbar [data-tab="${name}"]`).click();await sleep(115);}
  async function click(id){d.getElementById(id).click();await sleep(105);}
  function recorded(rx){return calls.some(c=>rx.test(c));}
  await open('home');await click('bVerify');
  assert(d.querySelector('#bVerify use[href="#ui-shield"]'),'忙碌结束后保留原来的 SVG 图标');
  assert(recorded(/verify\.sh$/),JSON.stringify({calls,errors,button:d.getElementById('bVerify').outerHTML}));
  assert.match(d.getElementById('log').textContent,/结果：/);exercised.push('首页：自检按钮和结果');
  assert.equal(d.getElementById('bMount').disabled,true,'paused blocks remount, not self-check');
  await click('bStReset');assert(d.getElementById('modal').classList.contains('show'));
  await click('mno');assert(!recorded(/stats\.sh reset$/));exercised.push('首页：取消重置统计不写入');
  await open('rules');await click('srcSync');assert(recorded(/adblock\.sh sources$/));exercised.push('规则：同步规则源');
  await open('lists');await click('bBlackCheck');assert(d.getElementById('tab-rules').classList.contains('active'));
  d.getElementById('dom').value='fixture.example';await click('bChk');
  assert(recorded(/adblock\.sh check-status fixture\.example$/));
  assert.match(d.getElementById('res').textContent,/手机当前规则：没找到拦截条目/);exercised.push('名单跳到规则：分别读取保存、生成和系统规则');
  await open('apps');await click('fwOn');assert(d.getElementById('modal').classList.contains('show'));
  await click('mno');assert(!recorded(/firewall_managed\.sh enable$/));
  await click('fwOn');await click('mok');assert(recorded(/firewall_managed\.sh enable$/));exercised.push('应用：防火墙取消不写入、确认只提交后台');
  await click('bScan');await click('mok');assert(recorded(/learn\.sh status$/));assert(!recorded(/scanall/));exercised.push('应用：空名单不提交重扫');
  await open('lists');w.__wlLoaded=false;w.__blLoaded=false;
  await click('sWl');await click('mok');await click('sBl');await click('mok');
  assert(!recorded(/wl_save|blacklist\.sh save/));exercised.push('名单：未加载的黑白名单不写入');
  const count=calls.length, section=d.getElementById('homeTools');
  assert.equal(section.open,false);
  d.querySelector('[data-skin-opt="aurora"]').click();
  assert.equal(section.open,true);assert.equal(d.querySelector('#skipCard details[data-classic]').open,true);
  d.querySelector('[data-skin-opt="neutral"]').click();
  assert.equal(section.open,false);assert.equal(d.querySelector('#skipCard details[data-classic]').open,false);
  assert.deepEqual(calls.slice(count),[],'换界面不调用后台');
  for(const icon of d.querySelectorAll('use[href^="#"]'))assert(d.getElementById(icon.getAttribute('href').slice(1)),icon.outerHTML);
  exercised.push('主题：经典默认展开、黑白分组和图标保留，切换不执行命令');
  const unbound=results.filter(r=>r.bound==='none');
  console.log(JSON.stringify({results,unbound,exercised,errors,mockBridgeCalls:calls.length},null,2));
  assert.deepEqual(errors,[],'WebUI uncaught errors');
  assert.deepEqual(unbound,[],'unbound controls');
})().catch(e=>{console.error(e);process.exitCode=1}).finally(()=>w.close());
