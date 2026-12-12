"""Generate Windows resources from the same vector as the Design catalog."""
from pathlib import Path
from PIL import Image,ImageDraw,ImageFont
import fitz,io
root=Path(__file__).parent/"assets"
doc=fitz.open(root/"clip.svg")
mark=Image.open(io.BytesIO(doc[0].get_pixmap(matrix=fitz.Matrix(8,8),alpha=True).tobytes())).convert("RGBA")
mark.save(root/"buffer.ico",sizes=[(x,x) for x in (16,20,24,32,40,48,64,128,256)])
for size in (32,64):
    mark.resize((size,size),Image.Resampling.LANCZOS).save(root/f"buffer-{size}.png")
for name,w,h,size in (("mark",192,192,132),("side",328,628,168)):
    panel=Image.new("RGB",(w,h),"#f3f3f3")
    badge=mark.resize((size,size),Image.Resampling.LANCZOS)
    panel.paste(badge,((w-size)//2,(h-size)//2 if h==192 else 154),badge)
    if h>192:
        face=ImageFont.truetype(root/"inter-ui.ttf",40)
        draw=ImageDraw.Draw(panel)
        draw.text((w//2,374),"native. / Clip",font=face,fill="#1a1a1a",anchor="mm")
    panel.save(root/f"setup-{name}.bmp")
