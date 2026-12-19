// 官网页面只展示最近五版；历史链接与原路径一致，资产和 SHA 真实可读。
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),crypto=require('node:crypto');
const root=path.join(__dirname,'..'),html=fs.readFileSync(path.join(root,'docs/index.html'),'utf8');
const start=html.indexOf('const VERSIONS=['),end=html.indexOf('// 滚动渐显',start);assert(start>=0&&end>start);
const box={innerHTML:''};vm.runInNewContext(html.slice(start,end),{document:{getElementById:()=>box}});
assert.equal((box.innerHTML.match(/<details>/g)||[]).length,5);
const labels=[...box.innerHTML.matchAll(/<summary><b>(.*?)<\/b>/g)].map(x=>x[1]);
assert(labels.every(x=>!x.includes('-test')),'展示名称应使用中文测试版');
const links=[...box.innerHTML.matchAll(/href="(\.\/[^\"]+\.zip(?:\.sha256)?)"/g)].map(x=>x[1]);
assert.equal(links.length,10);
for(let i=0;i<links.length;i+=2){
  const zip=path.join(root,'docs',links[i]),sha=path.join(root,'docs',links[i+1]);
  assert(fs.existsSync(zip),`缺少官网原路径文件 ${links[i]}`);assert(fs.existsSync(sha),`缺少校验 ${links[i+1]}`);
  const expected=fs.readFileSync(sha,'utf8').trim().split(/\s+/)[0];
  assert.equal(crypto.createHash('sha256').update(fs.readFileSync(zip)).digest('hex'),expected);
  if(i>0)assert(links[i].startsWith('./history/'),'历史下载保持原路径');
}
assert(html.includes('https://cdn.jsdelivr.net/gh/10086qaz-2025/ksu_adblock@main/docs/'),'主下载保持原 CDN 方式');
assert.match(html,/<a class="btn primary" href="https:\/\/cdn\.jsdelivr\.net\/gh\/10086qaz-2025\/ksu_adblock@main\/docs\/ksu_adblock-v3\.9\.108\.zip">下载安装包<\/a>/,'首页主按钮应保持正式版及原文字');
assert.match(html,/<a class="btn ghost" href="https:\/\/cdn\.jsdelivr\.net\/gh\/10086qaz-2025\/ksu_adblock@main\/docs\/ksu_adblock-v3\.9\.116-test\.zip">下载测试版<\/a>/,'测试版应与正式版分开');
console.log('官网五版、原下载路径及校验: OK');
