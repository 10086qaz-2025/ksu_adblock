const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path'),vm=require('node:vm'),cp=require('node:child_process');
const root=fs.mkdtempSync(path.join(os.tmpdir(),'netclean-feedback-test-'));
const moduleDir=path.join(root,'module'),scripts=path.join(moduleDir,'scripts'),data=path.join(root,'data'),download=path.join(root,'download');
for(const dir of [scripts,data,download])fs.mkdirSync(dir,{recursive:true});
const report=fs.readFileSync(path.join(__dirname,'../scripts/report.sh'),'utf8').replaceAll('/sdcard/Download',download);
fs.writeFileSync(path.join(scripts,'report.sh'),report);
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function genReport(share){'),b=html.indexOf("$('#bShare').onclick",a);assert(a>=0&&b>a);
const box={textContent:'',innerHTML:''},c=vm.createContext({MOD:moduleDir,window:{exportOperationLog:async()=>({available:true,enabled:true,consent:'decided',text:'2026-12-20T01:44:20.000Z\tTOAST\tmount_unfinished'})},
  setTimeout,clearTimeout,b64:s=>Buffer.from(s,'utf8').toString('base64'),$:()=>box,esc:s=>s,toast:()=>{},
  execR:async command=>{try{return{code:0,out:cp.execFileSync('sh',['-c',command],{env:{...process.env,ADB_DATA:data},encoding:'utf8'})}}catch(e){return{code:e.status||1,out:String(e.stdout||'')}}}});
vm.runInContext(html.slice(a,b),c);
(async()=>{try{await c.genReport(false);const files=fs.readdirSync(download);assert.equal(files.length,1);const text=fs.readFileSync(path.join(download,files[0]),'utf8');assert.match(text,/提示：挂载未完成，请核查挂载归属/);assert(!text.includes('mount_unfinished'));console.log('feedback integration: OK');}
finally{const resolved=fs.realpathSync(root),prefix=path.join(fs.realpathSync(os.tmpdir()),'netclean-feedback-test-');assert(resolved.startsWith(prefix));fs.rmSync(resolved,{recursive:true});}})().catch(e=>{console.error(e);process.exitCode=1});
