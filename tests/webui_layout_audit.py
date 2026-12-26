"""Chromium layout smoke test. Uses a local mocked bridge, not a phone."""

from pathlib import Path
from playwright.sync_api import sync_playwright


WEBUI = (Path(__file__).resolve().parents[1] / 'webroot/index.html').as_uri()
BRIDGE = r"""
Object.defineProperty(window,'indexedDB',{value:undefined});
window.ksu={exec(cmd,opt,cb){
  const out=/adblock\.sh home$/.test(cmd)?'enabled=1\nrules=170787\nlive=170786\nmounted=1\npaused=0\nsuspended=0\nauto=1\nhosts_match=0\nhosts_prepared=0\nhosts_mount_hint=old-module-file\nhosts_off_next_boot=1\nhosts_manager_can_stage=1\n':null;
  queueMicrotask(()=>window[cb]?.(out===null?1:0,out||''));
},listPackages(){return '[]'}};
"""
CHECK = """() => {
  const bad=[];
  for(const el of document.querySelectorAll('.brand button,#tabbar button,.tab.active button,.tab.active textarea,.tab.active summary')) {
    const b=el.getBoundingClientRect();
    if(!b.width||!b.height)continue;
    if(b.left < -1 || b.right > innerWidth+1)bad.push(el.id||el.textContent.trim());
  }
  return [document.documentElement.scrollWidth,innerWidth,bad];
}"""
GRID = """([first,second,full]) => {
  const [a,b,c]=[first,second,full].map(id=>document.getElementById(id).getBoundingClientRect());
  return a.width>0&&b.width>0&&Math.abs(a.width-b.width)<2&&Math.abs(a.top-b.top)<2&&
    Math.abs(c.left-a.left)<2&&Math.abs(c.right-b.right)<2;
}"""


def main():
    with sync_playwright() as p:
        with p.chromium.launch(args=['--no-sandbox', '--disable-dev-shm-usage']) as browser:
            for scheme in ('light', 'dark'):
                for width, height in ((320, 700), (390, 844), (640, 320)):
                    page = browser.new_page(viewport={'width': width, 'height': height}, color_scheme=scheme)
                    page.add_init_script(BRIDGE)
                    page.goto(WEBUI)
                    page.locator('#homeHeadline').get_by_text('手机还没用上新规则').wait_for()
                    errors = []
                    page.on('pageerror', lambda e: errors.append(str(e)))
                    for tab in ('home', 'rules', 'apps', 'lists'):
                        page.locator(f'#tabbar [data-tab={tab}]').evaluate('(e)=>e.click()')
                        page.locator('.tab.active details').evaluate_all('(all)=>all.forEach(e=>e.open=true)')
                        page.evaluate("""() => {
                          for(const e of document.querySelectorAll('.tab.active :is(#srcBody,#jtjBox,#fdBody,#mBody,#plBody,#exBody)'))e.hidden=false;
                        }""")
                        sw, iw, outside = page.evaluate(CHECK)
                        assert sw <= iw + 1 and not outside, (scheme, width, tab, sw, outside)
                        if tab == 'rules':
                            assert page.evaluate(GRID, ['impApply','impClear','impScan']), (scheme, width)
                        if tab == 'apps':
                            assert page.evaluate(GRID, ['jtjFileBtn','jtjCancel','jtjDo']), (scheme, width)
                    page.locator('#tabbar [data-tab=home]').evaluate('(e)=>e.click()')
                    page.locator('#bStReset').evaluate('(e)=>e.click()')
                    box = page.locator('#modal.show .box')
                    bounds = box.bounding_box()
                    assert bounds and bounds['y'] >= 0 and bounds['y'] + bounds['height'] <= height + 1
                    page.locator('#mmsg').evaluate("(e)=>e.textContent += '\\n重要说明。'.repeat(160)")
                    assert box.evaluate('(e)=>e.scrollHeight>e.clientHeight')
                    page.locator('#mno').evaluate('(e)=>e.click()')
                    a = page.locator('#tabbar [data-tab=home]')
                    assert a.evaluate('(e)=>parseFloat(getComputedStyle(e).fontSize)>=16 && e.offsetHeight>=44')
                    assert not errors, errors
                    page.close()
    print('24 页面组合 + 12 确认框：无横向溢出，底栏符合最小字号与触控尺寸。')


if __name__ == '__main__':
    main()
