"""Erzeugt das shoy-Branding (Logo, Icon, Installer-Bilder). Reine Pillow-Zeichnung, kein externes Asset."""
import math
from PIL import Image, ImageDraw, ImageFilter, ImageFont

S = 1536
R = 130 * S / 1024
W = 104 * S / 1024
CX = S / 2
CY_UP = 382 * S / 1024
CY_LO = 642 * S / 1024

def arc_mask():
    m = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(m)
    def arc(cy, a0, a1):
        ro = R + W / 2  # Pillow zeichnet die Strichbreite nach innen
        box = [CX - ro, cy - ro, CX + ro, cy + ro]
        d.arc(box, a0, a1, fill=255, width=int(W))
        for ang in (a0, a1):
            x = CX + R * math.cos(math.radians(ang))
            y = cy + R * math.sin(math.radians(ang))
            d.ellipse([x - W / 2, y - W / 2, x + W / 2, y + W / 2], fill=255)
    arc(CY_UP, 90, 335)
    arc(CY_LO, 270, 155)
    return m

def gradient(c0, c1):
    g = Image.new("RGB", (S, S))
    px = g.load()
    for y in range(S):
        for x in range(S):
            t = (x * 0.35 + y * 0.65) / S
            px[x, y] = (int(c0[0] + (c1[0] - c0[0]) * t), int(c0[1] + (c1[1] - c0[1]) * t), int(c0[2] + (c1[2] - c0[2]) * t))
    return g

def build_tile(size=1024):
    tile = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(tile)
    rad = int(S * 0.225)
    bg = Image.new("RGB", (S, S))
    bpx = bg.load()
    for y in range(S):
        c = (int(15 + 6 * y / S), int(23 + 8 * y / S), int(42 + 10 * y / S))
        for x in range(S):
            bpx[x, y] = c
    rmask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(rmask).rounded_rectangle([int(S*0.02), int(S*0.02), int(S*0.98), int(S*0.98)], radius=rad, fill=255)
    tile.paste(bg, (0, 0), rmask)
    d.rounded_rectangle([int(S*0.02), int(S*0.02), int(S*0.98), int(S*0.98)], radius=rad, outline=(38, 52, 76, 255), width=int(S*0.004))
    m = arc_mask()
    glow = Image.new("RGBA", (S, S), (34, 211, 238, 0))
    glow.putalpha(m.filter(ImageFilter.GaussianBlur(S * 0.03)).point(lambda v: int(v * 0.55)))
    tile.alpha_composite(glow)
    g = gradient((103, 232, 249), (20, 184, 166)).convert("RGBA")
    g.putalpha(m)
    tile.alpha_composite(g)
    return tile.resize((size, size), Image.LANCZOS)

def build_mark(size=256):
    m = arc_mask()
    g = gradient((103, 232, 249), (20, 184, 166)).convert("RGBA")
    g.putalpha(m)
    g = g.crop(g.getbbox())
    side = max(g.size)
    out = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    out.alpha_composite(g, ((side - g.size[0]) // 2, (side - g.size[1]) // 2))
    return out.resize((size, size), Image.LANCZOS)

tile = build_tile(1024)
tile.resize((512, 512), Image.LANCZOS).save("src/Shoy/Assets/shoy_logo.png")
build_mark(128).save("src/Shoy/Assets/shoy_mark.png")
tile.resize((256, 256), Image.LANCZOS).save("src/Shoy/Assets/shoy.ico", format="ICO", sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])

wiz = Image.new("RGB", (164, 314), (11, 16, 32))
t = tile.resize((120, 120), Image.LANCZOS)
wiz.paste(t, (22, 60), t)
dr = ImageDraw.Draw(wiz)
try:
    f = ImageFont.truetype("/usr/share/fonts/opentype/inter/InterDisplay-Medium.otf", 30)
    f2 = ImageFont.truetype("/usr/share/fonts/opentype/inter/InterDisplay-Medium.otf", 11)
except Exception:
    f = f2 = ImageFont.load_default()
dr.text((22, 196), "shoy", fill=(230, 234, 240), font=f)
dr.text((22, 238), "Windows-Optimierung", fill=(139, 149, 165), font=f2)
wiz.save("installer/wizard.bmp")
small = Image.new("RGB", (55, 58), (11, 16, 32))
t2 = tile.resize((48, 48), Image.LANCZOS)
small.paste(t2, (3, 5), t2)
small.save("installer/wizard_small.bmp")
print("branding ok")
