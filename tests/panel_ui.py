"""Run with Playwright and Chromium. Optional CHROMIUM and SHOTS select the browser and output directory."""
from pathlib import Path
import base64
from playwright.sync_api import sync_playwright
import os
ui=Path(__file__).resolve().parents[1]/'ui'
html=(ui/'index.html').read_text()
for k,f in [('STYLE','style.css'),('SCRIPT','script.js')]:
 html=html.replace('__'+k+'__',((ui/'native-ui.v2.css').read_text() if k=='STYLE' else '')+(ui/f).read_text())
for k,f in [('FONT','inter-ui.ttf'),('ICON','buffer-64.png')]:
 html=html.replace('__'+k+'__',base64.b64encode((ui.parent/'assets'/f).read_bytes()).decode())
html=html.replace('<script>','<script>window.calls=[];window.ipc={postMessage:s=>calls.push(JSON.parse(s))};</script><script>')
with sync_playwright() as pw:
 b=pw.chromium.launch(executable_path=os.environ.get('CHROMIUM'),args=['--no-sandbox','--disable-gpu'])
 p=b.new_page(viewport={'width':420,'height':493},device_scale_factor=2)
 p.set_default_timeout(2500)
 errors=[]
 p.on('pageerror',lambda e: errors.append(str(e)))
 p.set_content(html)
 rows=[dict(id=i+1,title=name,kind=kind,pinned=i==0,time=0) for i,(name,kind) in enumerate([('native. / Дизайн приложений','text'),('Снимок — 12 декабря.png','file'),('Документы и договоры','text'),('Материалы проекта.zip','file'),('Список задач на неделю','text')])]
 for theme in ['light','dark']:
  p.evaluate('t=>window.buffer.appearance(t)',theme)
  p.evaluate('d=>window.buffer.paint(d)',dict(rows=rows,view='all',queue=0,open=True,reset=True,status=''))
  p.evaluate("window.buffer.settings({paused:false, capture:true, win_v:true, startup:false})")
  p.evaluate('document.fonts.ready')
  assert p.evaluate("()=>document.body.scrollWidth<=420")
  assert p.locator('.pin').count()==5
  assert p.locator('svg[data-shape=archive]').count()==1
  if os.environ.get('SHOTS'): p.screenshot(path=str(Path(os.environ['SHOTS'])/('clip-'+theme+'.png')))
 p.click('#capture')
 p.click('#pause')
 p.click('.entry:first-child .pin')
 assert all(any(e["action"]==cmd for e in p.evaluate("calls")) for cmd in ["toggle_pin","capture","change_setting"])
 p.evaluate("window.buffer.settings({paused:true, capture:false, win_v:true, startup:false})")
 assert not p.is_visible('#capture')
 assert p.get_attribute('#pause','aria-pressed')=='true'
 p.click('#filter')
 p.get_by_text('Закреплённые',exact=True).click()
 assert p.evaluate("calls.some(e=>e.view==='pinned')")
 p.evaluate("d=>buffer.paint(d)",dict(rows=rows[:1],view='pinned',queue=0,open=False,reset=True,status='Запись приостановлена'))
 for width in [320,375,420]:
  p.set_viewport_size(dict(width=width,height=450))
  assert p.evaluate("()=>[...document.querySelectorAll('.panel,.tools,.titlebar,.pick,.entry')].every(e=>e.scrollWidth<=e.clientWidth+1)")
 p.click('#options')
 p.click('[data-setting="pause"]')
 assert any('pause' in str(m) for m in p.evaluate('calls'))
 assert not errors,errors
 print('Clip UI OK')
