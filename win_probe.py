from ctypes import WinDLL, Structure, c_void_p, c_wchar_p, c_uint, c_int, c_size_t, c_ssize_t, byref, create_string_buffer, create_unicode_buffer, memmove, sizeof
from ctypes.wintypes import BOOL, DWORD, WORD, LONG, HWND, HANDLE, RECT
from pathlib import Path
import os
import struct
import sys
import time
import uuid

user = WinDLL("user32", use_last_error=True)
kernel = WinDLL("kernel32", use_last_error=True)
gdi = WinDLL("gdi32", use_last_error=True)

def method(dll, name, args, result):
    fn = getattr(dll, name)
    fn.argtypes, fn.restype = args, result
    return fn

bind = lambda name, args, result: method(user, name, args, result)
post = bind("PostMessageW", [HWND, c_uint, c_size_t, c_ssize_t], BOOL)
send = bind("SendMessageW", [HWND, c_uint, c_size_t, c_ssize_t], c_ssize_t)
find = bind("FindWindowW", [c_wchar_p, c_wchar_p], HWND)
ctl = bind("GetDlgItem", [HWND, c_int], HWND)
visible = bind("IsWindowVisible", [HWND], BOOL)
caption = bind("SetWindowTextW", [HWND,c_wchar_p],BOOL)

def await_value(action, expected, message, time_limit=6):
    deadline = time.monotonic() + time_limit
    while time.monotonic() < deadline:
        value = action()
        if expected(value):
            return value
        time.sleep(0.06)
    raise AssertionError(f"{message}. Last value: {value!r}")

def screenshot(window, destination):
    from PIL import Image
    rect = RECT()
    assert bind("GetWindowRect",[HWND,c_void_p],BOOL)(window,byref(rect))
    width,height = rect.right-rect.left,rect.bottom-rect.top
    dc = bind("GetWindowDC",[HWND],HANDLE)(window)
    memory = method(gdi,"CreateCompatibleDC",[HANDLE],HANDLE)(dc)
    bitmap = method(gdi,"CreateCompatibleBitmap",[HANDLE,c_int,c_int],HANDLE)(dc,width,height)
    select = method(gdi,"SelectObject",[HANDLE,HANDLE],HANDLE)
    prior = select(memory,bitmap)
    assert bind("PrintWindow",[HWND,HANDLE,c_uint],BOOL)(window,memory,2)
    select(memory,prior)
    header = create_string_buffer(struct.pack("<IiiHHIIiiII",40,width,-height,1,32,0,width*height*4,0,0,0,0))
    content = create_string_buffer(width*height*4)
    output = method(gdi,"GetDIBits",[HANDLE,HANDLE,c_uint,c_uint,c_void_p,c_void_p,c_uint],c_int)
    assert output(memory,bitmap,0,height,content,header,0) == height
    Image.frombytes("RGB",(width,height),content.raw,"raw","BGRX").save(destination)
    method(gdi,"DeleteObject",[HANDLE],BOOL)(bitmap)
    method(gdi,"DeleteDC",[HANDLE],BOOL)(memory)
    bind("ReleaseDC",[HWND,HANDLE],c_int)(window,dc)
