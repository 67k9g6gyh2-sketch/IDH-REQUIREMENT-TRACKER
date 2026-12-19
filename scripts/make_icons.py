#!/usr/bin/env python3
"""App icons for the Home Screen and notifications (navy tile, white "IM")."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

OUT = Path(__file__).resolve().parent.parent / "web" / "icons"
OUT.mkdir(parents=True, exist_ok=True)
FONT = "/usr/share/fonts/opentype/inter/Inter-Bold.otf"
NAVY = (31, 59, 115, 255)


def tile(size, pad=0.0, radius=0.22, fg=(255, 255, 255, 255), bg=NAVY, transparent=False):
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    if not transparent:
        if radius:
            d.rounded_rectangle([0, 0, size - 1, size - 1], radius=int(size * radius), fill=bg)
        else:
            d.rectangle([0, 0, size, size], fill=bg)
    inner = size * (1 - 2 * pad)
    font = ImageFont.truetype(FONT, int(inner * 0.42))
    box = d.textbbox((0, 0), "IM", font=font)
    w, h = box[2] - box[0], box[3] - box[1]
    d.text(((size - w) / 2 - box[0], (size - h) / 2 - box[1]), "IM", font=font, fill=fg)
    return img


tile(192).save(OUT / "icon-192.png")
tile(512).save(OUT / "icon-512.png")
tile(512, pad=0.12, radius=0).save(OUT / "maskable-512.png")       # full-bleed for Android masks
tile(180, radius=0).save(OUT / "apple-touch-icon.png")             # iOS rounds the corners itself
tile(72, transparent=True).save(OUT / "badge-72.png")              # monochrome notification badge
print("icons written to", OUT)
