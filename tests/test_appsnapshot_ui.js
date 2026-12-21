const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function readAppSnapshot(){'),b=html.indexOf('\nconst readSet=',a);assert(a>=0&&b>a);
let response={code:0,out:''};
const c=vm.createContext({MOD:'/module',APP_CACHE_TTL:300000,BUILTIN_NAMES:{android:'Android'},
  localStorage:{getItem:()=>'{"pkg.user":"名字"}'},execR:async()=>response,Date,Set,Number,Object,Array,String,JSON});
vm.runInContext(html.slice(a,b),c);
const make=(seconds,rows='system\tandroid\nuser\tpkg.user\n',end='end\t2\n')=>'freshness=fresh\napps_snapshot=v1\ntime\t'+seconds+'\nboot\tabc-123\n'+rows+end;
(async()=>{
 const now=Math.floor(Date.now()/1000);response.out=make(now);const good=await c.readAppSnapshot();
 assert(good);assert.deepEqual(Array.from(good.apps,x=>x.p),['pkg.user','android']);assert.equal(good.apps[0].n,'名字');assert(good.sys.has('android'));
 for(const text of [make(now,'system\tandroid\nuser\tpkg.user\n',''),make(now,'system\tandroid\nuser\tpkg.user\n','end\t1\n'),make(now,'system\tandroid\nuser\tbad;cmd\n'),make(now,'system\tandroid\nuser\tandroid\n'),make(now-301),make(now+60)]){
   response.out=text;assert.equal(await c.readAppSnapshot(),null);
 }
 response={code:1,out:make(now)};assert.equal(await c.readAppSnapshot(),null);
 console.log('background app snapshot UI: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
