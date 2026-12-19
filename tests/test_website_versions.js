// 官网页面只展示最近五版；历史链接与原路径一致，资产和 SHA 真实可读。
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),crypto=require('node:crypto');
const root=path.join(__dirname,'..'),html=fs.readFileSync(path.join(root,'docs/index.html'),'utf8');
const start=html.indexOf('const VERSIONS=['),end=html.indexOf('// 滚动渐显',start);assert(start>=0&&end>start);
const box={innerHTML:''};vm.runInNewContext(html.slice(start,end),{document:{getElementById:()=>box}});
assert.equal((box.innerHTML.match(/<details>/g)||[]).length,5);
const labels=[...box.innerHTML.matchAll(/<summary><b>(.*?)<\/b>/g)].map(x=>x[1]);
assert(labels.every(x=>!x.includes('-test')),'展示名称应使用中文测试版');
assert.deepEqual(labels,['v3.9.122 测试版','v3.9.121 测试版','v3.9.120 测试版','v3.9.119 测试版','v3.9.118 测试版']);
assert.doesNotMatch(box.innerHTML,/<a\b[^>]*(?:\.zip|\bdownload\b)/,'历史记录不提供安装包下载');
for(let i=0;i<labels.length;i++){
  const filename=`ksu_adblock-v3.9.${122-i}-test.zip`,dir=i?'history':'';
  const zip=path.join(root,'docs',dir,filename),sha=zip+'.sha256';
  assert(fs.existsSync(zip),`缺少官网原路径文件 ${zip}`);assert(fs.existsSync(sha),`缺少校验 ${sha}`);
  const expected=fs.readFileSync(sha,'utf8').trim().split(/\s+/)[0];
  assert.equal(crypto.createHash('sha256').update(fs.readFileSync(zip)).digest('hex'),expected);
}
assert.match(html,/href="\.\/ksu_adblock-v3\.9\.122-test\.zip\.sha256"/,'保留最新版校验链接');
assert.equal((html.match(/href="[^"#]*\.zip"/g)||[]).length,1,'全站仅一个安装包下载入口');
assert(html.includes('https://cdn.jsdelivr.net/gh/10086qaz-2025/ksu_adblock@main/docs/'),'主下载保持原 CDN 方式');
const cta=html.match(/<div class="cta2 rise d3">([\s\S]*?)<\/div>/)[1];
const buttons=[...cta.matchAll(/<a class="btn ([^"]+)" href="([^"]+)">([^<]+)<\/a>/g)];
assert.deepEqual(buttons.map(x=>[x[1],x[2],x[3]]),[
  ['primary','https://cdn.jsdelivr.net/gh/10086qaz-2025/ksu_adblock@main/docs/ksu_adblock-v3.9.122-test.zip','下载安装包'],
  ['ghost','#changes','版本更新']
]);
assert.match(html,/<a class="ghbtn" href="https:\/\/github\.com\/10086qaz-2025\/ksu_adblock"[^>]*aria-label="GitHub 仓库"/);
assert.match(html,/<span class="badge">v3\.9\.122 测试版<\/span>/);
assert.doesNotMatch(html,/<span class="badge">v3\.9\.108 正式版<\/span>/,'首页只展示最新下载版本');
const stableBox={innerHTML:''};
vm.runInNewContext(html.slice(start,end).replace('v3.9.122-test','v3.9.122'),{document:{getElementById:()=>stableBox}});
assert.match(stableBox.innerHTML,/<summary><b>v3\.9\.122 正式版<\/b>/,'正式版历史标签应标明正式版');
console.log('官网五版、原下载路径及校验: OK');
