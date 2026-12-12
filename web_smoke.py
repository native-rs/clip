from ctypes import byref,c_void_p,c_int,c_uint
from ctypes.wintypes import POINT
from pathlib import Path
import json
import os
import subprocess
import sys
import time
import tkinter as tk

from PIL import Image,ImageDraw,ImageGrab,ImageStat
from win_probe import BOOL, HWND, RECT, await_value, bind, find, post, visible

exe, stage=(Path(arg).resolve() for arg in sys.argv[1:3])
stage.mkdir(parents=True,exist_ok=True)
fixture=stage/"large-screen.png"
if not fixture.exists():
    image=Image.new("RGB",(3840,2160))
    draw=ImageDraw.Draw(image)
    for y in range(2160):
        draw.line((0,y,3839,y), fill=(y%223,y%151,y%199))
    image.save(fixture)
root=tk.Tk()
root.overrideredirect(True)
root.attributes('-topmost',True)
canvas=tk.Canvas(root,width=530,height=610,highlightthickness=0,background="#2d3239")
canvas.pack(fill="both",expand=True)
canvas.create_oval(-148,-130,430,449,fill="#9dabb8",outline="")
canvas.create_oval(146,218,759,677,fill="#565e68",outline="")
for x in range(41,493,9):
    canvas.create_line(x,0,x,610,fill="#b5bbc1",width=1)
root.geometry(f"530x610+{max(0,root.winfo_screenwidth()-540)}+{max(0,root.winfo_screenheight()-635)}")
root.update()

def scene(stress):
    ext="stress" if stress else "basic"
    report=stage/(ext+".json")
    copied=stage/"copied.txt"
    report.unlink(missing_ok=True)
    copied.unlink(missing_ok=True)
    env={**os.environ,"BUFFER_TEST_DIR":str(stage),"BUFFER_TEST_REPORT":str(report),"BUFFER_TEST_COPY":str(copied)}
    if stress: env["BUFFER_STRESS_IMAGE"]=str(fixture)
    process=subprocess.Popen([str(exe),"--preview","--background"],env=env,creationflags=subprocess.CREATE_NO_WINDOW)
    hwnd=None
    try:
        hwnd=await_value(lambda:find("Buffer.Clipboard.Preview",None),bool,"Window missing",12)
        def open_preview():
            if visible(hwnd): return True
            post(hwnd,0x8001,0,0)
            return False
        await_value(open_preview,bool,"WebView did not load",14)
        time.sleep(.65)
        if not stress:
            rect=RECT()
            assert bind("GetWindowRect",[HWND,c_void_p],BOOL)(hwnd,byref(rect))
            x=min(92,max(30,root.winfo_screenwidth()-(rect.right-rect.left)-50))
            y=min(105,max(30,root.winfo_screenheight()-(rect.bottom-rect.top)-50))
            root.geometry(f"530x610+{x-48}+{y-55}")
            root.update()
            move=bind("SetWindowPos",[HWND, HWND, c_int, c_int, c_int, c_int, c_uint],BOOL)
            move(hwnd,HWND(-1),x,y,0,0,0x11)
            time.sleep(.35)
            bind("GetWindowRect",[HWND,c_void_p],BOOL)(hwnd,byref(rect))
            hit=bind("WindowFromPoint",[POINT],HWND)
            is_child=bind("IsChild",[HWND,HWND],BOOL)
            for px,py in ((rect.left+30,rect.top+55),(rect.right-30,rect.bottom-25)):
                surface=hit(POINT(px,py))
                assert surface==hwnd or is_child(hwnd,surface), "Another window covers the preview"
            clip=(rect.left-9,rect.top-9,rect.right+9,rect.bottom+9)
            capture=ImageGrab.grab(bbox=clip,all_screens=False)
            sample=(rect.right-108,rect.top+55,rect.right-30,rect.top+68)
            levels=[]
            corners=[]
            for tint in ("#101010","#ebebeb"):
                item=canvas.create_rectangle(0,0,530,610,fill=tint,outline="")
                root.update()
                time.sleep(.35)
                levels.append(ImageStat.Stat(ImageGrab.grab(bbox=sample)).mean)
                if tint == "#101010":
                    proof=ImageGrab.grab(bbox=clip)
                    proof.save(stage/"corners.png")
                    for px,py in ((10,10),(proof.width-11,10),(10,proof.height-11),(proof.width-11,proof.height-11)):
                        corners.append(max(proof.getpixel((px,py))))
                canvas.delete(item)
            delta=max(abs(light-dark) for dark,light in zip(*levels))
            assert max(corners) <= 25, f"Window leaked into corners: {corners}"
            assert abs(delta) < 10, f"History must have an opaque backdrop: {levels}"
            capture.save(stage/"preview.png")
            root.update()
            if "--capture-demo" in sys.argv:
                post(hwnd,0x800c,2,0)
                time.sleep(.45)
                ImageGrab.grab(bbox=clip).save(stage/"demo-search.png")
            post(hwnd,0x800c,1,0)
            time.sleep(.35)
            ImageGrab.grab(bbox=clip).save(stage/"settings.png")
            print(f"backdrop level difference {delta:.1f}",flush=True)
        post(hwnd,0x800c,0,0)
        await_value(report.exists,bool,"Web UI test did not report",10)
        data=json.loads(report.read_text(encoding="utf-8"))
        assert data["ok"],data
        if not stress:
            await_value(copied.exists,bool,"The selected record was not copied")
            assert copied.read_text(encoding="utf-8")=="Забрать заказ после шести"
            await_value(lambda:visible(hwnd),lambda yes:not yes,"The panel did not close")
        print(ext,json.dumps(data,ensure_ascii=False))
    finally:
        if hwnd: post(hwnd,0x8004,0,0)
        else: process.terminate()
        try:
            process.wait(9)
        except subprocess.TimeoutExpired:
            process.terminate()
            process.wait(4)
            raise

try:
    scene(False)
    scene(True)
finally:
    root.destroy()
