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
assert.match(html,/radial-gradient\(88% 50% at 12% 0%,rgba\(190,192,198,\.20\)/,'深色背景需要层次光晕');
assert.match(html,/--bg1:#1B1E25; --bg2:#15171C; --bg3:#101217/,'深色背景不能纯黑');
assert.match(html,/radial-gradient\(86% 50% at 14% 0%,rgba\(255,255,255,\.95\)/,'浅色背景需要柔光');
assert.doesNotMatch(html,/repeating-linear-gradient\(115deg/,'背景不应使用单调斜纹');
assert.match(html,/:not\(\[data-skin\]\),\[data-skin="neutral"\]\) body::before/,'默认主题也应有背景');
assert.match(html,/--card-bg:linear-gradient\(145deg,rgba\(255,255,255,\.88\)/);
assert.match(html,/--card-bg:linear-gradient\(145deg,rgba\(55,57,64,\.82\)/);
assert.match(html,/button\.sec\{\s*background:linear-gradient\(155deg/,'次按钮需要玻璃层次');
assert.match(html,/button\.sec:not\(\.on\)\{background:linear-gradient\(155deg/,'深色次按钮不应覆盖选中态');
assert.match(html,/--tab-bg:linear-gradient\(140deg,rgba\(56,56,61,\.95\)/,'深色导航需要玻璃层次');
assert.match(html,/box-shadow:inset 0 1px 0 rgba\(255,255,255,\.18\),0 2px 7px/,'按钮需要克制的边缘光晕');
// Conservative endpoint checks for text against the lightest and darkest glass surfaces.
assert(contrast(rgb('1B1C20'),rgb('E2E4E9'))>=4.5);
assert(contrast(rgb('F5F6F8'),rgb('595A61'))>=4.5);
console.log('黑白主题颜色对比、柔光、层次和焦点样式: OK');
