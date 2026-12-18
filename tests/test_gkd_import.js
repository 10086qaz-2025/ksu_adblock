// 真实导入处理函数的隔离测试：GKD 原生 JSON 不得被扁平化或保存。
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '../webroot/index.html'), 'utf8');
const elements = {
  '#jtjDo': {}, '#jtjIn': {value: ''}, '#jtjBox': {dataset: {mode:'gkd'}},
  '#jtjOut': {hidden:true, textContent:''}, '#impTip': {}
};
let saves = 0;
const ctx = vm.createContext({
  console, Array, Object, Set, String, JSON,
  $: id => elements[id], busy: (_button, fn) => fn(),
  toast(){}, askText(){throw new Error('should not ask to save')},
  saveRuleSet(){saves++; throw new Error('must not save GKD')},
});
let a = html.indexOf('function json5ish('), b = html.indexOf("$('#jtjDo').onclick=", a);
assert(a >= 0 && b > a);
vm.runInContext(html.slice(a, b), ctx);
a = b; b = html.indexOf('// ---- 无障碍跳过 APK ----', a);
assert(b > a);
vm.runInContext(html.slice(a, b), ctx);

(async () => {
  const subscription = JSON.stringify({apps:[{id:'com.example.app',groups:[{
    rules:[{matches:'[text="跳过广告"]', excludeMatches:'[text="付款"]'}]
  }]}], globalGroups:[{rules:[{matches:'[text="跳过"]'}]}]});
  for (const mode of ['gkd', 'jtj']) {
    elements['#jtjBox'].dataset.mode = mode;
    elements['#jtjIn'].value = subscription;
    elements['#jtjOut'].textContent = '';
    await elements['#jtjDo'].onclick({currentTarget:{}});
    assert.match(elements['#jtjOut'].textContent, /暂不.*转换/);
  }
  if (process.env.GKD_SAMPLE) {
    elements['#jtjBox'].dataset.mode = 'jtj';
    elements['#jtjIn'].value = fs.readFileSync(process.env.GKD_SAMPLE, 'utf8');
    elements['#jtjOut'].textContent = '';
    await elements['#jtjDo'].onclick({currentTarget:{}});
    assert.match(elements['#jtjOut'].textContent, /暂不.*转换/);
    console.log('Real GKD sample rejected safely');
  }
  assert.equal(saves, 0);
  console.log('GKD fail-closed: OK');
})().catch(e => { console.error(e); process.exitCode = 1; });
