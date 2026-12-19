const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
assert.match(html,/无障碍服务名称：净网 · 开屏跳过/);
assert.match(html,/开屏跳过总开关/);
assert.match(html,/一键修复/);
assert(!html.includes('id="apkToggle"'), '无障碍不再有独立开关，统一由开屏总开关控制');
console.log('无障碍入口与系统服务名称: OK');
