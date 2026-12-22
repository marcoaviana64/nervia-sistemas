#!/usr/bin/env python3
# Ícones (adaptável, redondo e antigo) e banner do app NVKaraoke (karaoke-tv/). Uso: python3 ferramentas/karaoke_icone.py
import os
from PIL import Image, ImageDraw, ImageFont
RES = "karaoke-tv/app/src/main/res"; F = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
FUNDO, OURO, ROSA, CREME = (38, 21, 63), (255, 201, 60), (255, 93, 143), (255, 246, 230)
LUZ = [OURO, ROSA, (75, 224, 165), (92, 200, 255)]
def mic(tam, esc=1.0):
    s = 1024; im = Image.new("RGBA", (s, s)); d = ImageDraw.Draw(im)
    d.rounded_rectangle((452, 470, 572, 850), 50, fill=CREME); d.polygon([(400, 440), (624, 440), (572, 560), (452, 560)], fill=ROSA)
    d.ellipse((332, 140, 692, 500), fill=OURO)
    for k in (-90, 0, 90):
        d.arc((332 + abs(k) * .3, 140 + k * .9 + 60, 692 - abs(k) * .3, 380 + k * .9 + 60), 20, 160, fill=(43, 21, 0), width=16)
    im = im.rotate(-32, resample=Image.BICUBIC); n = int(tam * esc)
    f = Image.new("RGBA", (tam, tam)); f.alpha_composite(im.resize((n, n), Image.LANCZOS), ((tam - n) // 2, (tam - n) // 2)); return f
for nome, k in dict(mdpi=1, hdpi=1.5, xhdpi=2, xxhdpi=3, xxxhdpi=4).items():
    p = f"{RES}/mipmap-{nome}"; os.makedirs(p, exist_ok=True); t = int(48 * k)
    mic(int(108 * k), .68).save(p + "/ic_launcher_foreground.png")
    for arq, raio in (("ic_launcher", .22), ("ic_launcher_round", .5)):
        g = Image.new("L", (t * 4, t * 4)); ImageDraw.Draw(g).rounded_rectangle((0, 0, t * 4 - 1, t * 4 - 1), t * 4 * raio, fill=255)
        im = Image.new("RGBA", (t, t), FUNDO + (255,)); im.alpha_composite(mic(t, .92)); im.putalpha(g.resize((t, t), Image.LANCZOS)); im.save(f"{p}/{arq}.png")
b = Image.new("RGBA", (640, 360), FUNDO + (255,)); d = ImageDraw.Draw(b)
for i in range(16): d.ellipse((12 + i * 40, 0, 30 + i * 40, 28), fill=LUZ[i % 4])
b.alpha_composite(mic(250), (10, 70)); d.text((226, 150), "NVKaraoke", font=ImageFont.truetype(F, 62), fill=OURO)
os.makedirs(RES + "/drawable-xhdpi", exist_ok=True); b.convert("RGB").save(RES + "/drawable-xhdpi/banner.png")
