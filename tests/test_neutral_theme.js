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
// Buttons have a 78% accent to 22% white gradient; test its lightest end too.
const mix=(a,b)=>a.map((x,i)=>x*.78+b[i]*.22);
assert(contrast(white,mix(light,white))>=4.5);
assert(contrast(ink,dark)>=4.5);
assert.match(html,/radial-gradient\(88% 48% at 12% -10%,rgba\(148,163,188,\.16\)/,'深色背景需要层次光晕');
assert.match(html,/--bg1:#1B1E25; --bg2:#15171C; --bg3:#101217/,'深色背景不能纯黑');
console.log('黑白主题颜色对比和焦点样式: OK');
