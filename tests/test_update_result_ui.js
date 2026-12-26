const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('function updateResultMessage('),end=html.indexOf('\n}',start)+2;
assert(start>=0&&end>start);
const c=vm.createContext({});vm.runInContext(html.slice(start,end),c);
const result=(code,text)=>Array.from(c.updateResultMessage(code,text));
assert.match(result(null,'')[0],/不要重复下载/);
 assert.equal(result(1,'UPDATE_FAILED: 挂载失败')[1],'warn');
 assert.match(result(1,'hosts-candidate-pending=1\nUPDATE_FAILED: 挂载失败')[0],/已保存.*还没用上/);
assert.match(result(0,'UPDATE_EXIT=0')[0],/不完整/);
 assert.match(result(0,'✗ 下载失败，已保留旧规则\nDONE\n')[0],/有些规则没下载到/);
 assert.match(result(0,'拦截仍处于临时暂停\nDONE\n')[0],/暂停/);
 assert.match(result(0,'apply-deferred\nDONE\n')[0],/这次没切换/);
// KSU 下已有本模块挂载（更新规则时被识别为自有旧挂载）：
// 暂存 + 待确认必须优先提示“下次开机生效”，不能显示成更新未完成。
assert.match(result(1,'hosts-candidate-pending=1\nhosts-staged-for-reboot=1\nUPDATE_FAILED: 挂载失败\nDONE\n')[0],/下次完整开机/);
assert.equal(result(0,'DONE\n')[1],'ok');
console.log('update result UI: OK');
