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
assert.match(html,/radial-gradient\(88% 48% at 12% -10%,rgba\(148,163,188,\.16\)/,'深色背景需要层次光晕');
assert.match(html,/--bg1:#1B1E25; --bg2:#15171C; --bg3:#101217/,'深色背景不能纯黑');
assert.match(html,/repeating-linear-gradient\(115deg,rgba\(40,43,50,\.018\)/,'浅色背景需要细纹理');
assert.match(html,/repeating-linear-gradient\(115deg,rgba\(255,255,255,\.018\)/,'深色背景需要细纹理');
assert.match(html,/:not\(\[data-skin\]\),\[data-skin="neutral"\]\) body::before/,'默认主题也应有背景');
assert.match(html,/--card-bg:linear-gradient\(155deg,#FFFFFF/);
assert.match(html,/--card-bg:linear-gradient\(155deg,#25262C/);
assert.match(html,/box-shadow:inset 0 1px 0 rgba\(255,255,255,\.18\),0 2px 7px/,'按钮需要克制的边缘光晕');
console.log('黑白主题颜色对比、纹理、层次和焦点样式: OK');
