const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
assert(html.includes('--ac:#202124; --on-ac:#FFFFFF'));
assert(html.includes('--ac:#E8EAED; --on-ac:#141518'));
assert(html.includes('html[data-skin="aurora"]'));
assert(html.includes(':focus-visible'));
function rgb(s){return s.match(/../g).map(v=>parseInt(v,16)/255)}
function lum(a){return a.map(x=>x<=.04045?x/12.92:((x+.055)/1.055)**2.4).reduce((v,x,i)=>v+x*[.2126,.7152,.0722][i],0)}
function contrast(a,b){const [x,y]=[lum(a),lum(b)].sort((x,y)=>y-x);return (x+.05)/(y+.05)}
const white=rgb('FFFFFF'),light=rgb('202124'),dark=rgb('E8EAED'),ink=rgb('141518');
// Primary buttons keep solid accent backgrounds for predictable contrast.
assert(contrast(white,light)>=4.5);
assert(contrast(ink,dark)>=4.5);
assert.match(html,/radial-gradient\(88% 50% at 12% 0%,rgba\(190,190,190,\.20\)/,'深色背景需要中性柔光');
assert.match(html,/--bg1:#1B1E25; --bg2:#15171C; --bg3:#101217/,'深色背景不能纯黑');
assert.match(html,/radial-gradient\(86% 50% at 14% 0%,rgba\(255,255,255,\.95\)/,'浅色背景需要柔光');
assert.match(html,/radial-gradient\(ellipse 80% 38%/,'默认背景需要轻量轮廓');
assert.doesNotMatch(html,/repeating-linear-gradient\(115deg/,'背景不应使用单调斜纹');
assert.match(html,/:not\(\[data-skin\]\),\[data-skin="neutral"\]\) body::before/,'默认主题也应有背景');
assert.match(html,/--card-bg:linear-gradient\(145deg,rgba\(255,255,255,\.88\)/);
assert.match(html,/--card-bg:linear-gradient\(145deg,rgba\(55,57,64,\.82\)/);
assert.match(html,/button\.sec\{\s*background:rgba\(255,255,255,\.38\);border-color:rgba\(30,30,30,\.14\);box-shadow:none/,'浅色次按钮用透明层和细线');
assert.match(html,/button\.sec:not\(\.on\)\{background:rgba\(255,255,255,\.06\).*box-shadow:none/,'深色次按钮保持轻量且不覆盖选中态');
assert.match(html,/--tab-bg:linear-gradient\(140deg,rgba\(46,46,46,\.96\)/,'深色导航需要半透明层次');
assert.match(html,/#tabbar \.ind\{box-shadow:none\}/,'导航指示器不使用拟物重阴影');
assert.match(html,/\.seg button\.on\{background:var\(--ac\);color:var\(--on-ac\);box-shadow:none\}/,'分段控件选中态保持清晰');
assert.match(html,/#tabbar\{[^}]*backdrop-filter:none/s,'导航不引入实时模糊');
// Conservative endpoint checks for text against the lightest and darkest glass surfaces.
assert(contrast(rgb('1B1C20'),rgb('E2E4E9'))>=4.5);
assert(contrast(rgb('F5F6F8'),rgb('595A61'))>=4.5);
// Decorative glass is static, monochrome, non-interactive, and scoped to neutral.
const neutralCardLayers=[...html.matchAll(/html:is\(:not\(\[data-skin\]\),\[data-skin="neutral"\]\) \.card::before\{([^}]*)\}/g)].map(m=>m[1]);
const visibleLayers=neutralCardLayers.filter(layer=>!/^display:none\s*$/.test(layer));
assert.match(html,/\.card::before\{display:none\}/,'新控制台不再给每张中性卡片画装饰层');
assert.match(visibleLayers[0],/pointer-events:none/,'装饰层不得遮挡操作');
for(const layer of visibleLayers){
  assert.match(layer,/radial-gradient\(ellipse/);
  assert.doesNotMatch(layer,/(?:backdrop-filter|filter)\s*:/,'不能使用实时模糊');
  for(const color of layer.matchAll(/rgba\((\d+),(\d+),(\d+),/g))
    assert.equal(new Set(color.slice(1,4)).size,1,'装饰层必须保持灰阶');
}
assert.match(html,/\.status-contours\{[^}]*pointer-events:none/);
assert.match(html,/\.apps-snapshot\{border-left:4px solid var\(--warn\)\}/,'警示颜色保留');
assert.match(html,/\.pill\.on\{color:var\(--ok\)\}\.pill\.off\{color:var\(--bad\)\}/,'状态颜色保留');
console.log('黑白主题颜色对比、柔光、层次和焦点样式: OK');
