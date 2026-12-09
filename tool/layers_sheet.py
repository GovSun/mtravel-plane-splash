#!/usr/bin/env python3
"""Sheet of the splash layers (docs/layers.png): each layer on a checkerboard, where it sits on the art.

Usage: python3 tool/layers_sheet.py [LAYERS_DIR] [OUT]
Defaults: assets/splash/scene/ -> docs/layers.png
"""
import json
import os
import sys

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.dirname(HERE)
SCALE = 0.25          # art px -> sheet px
PAD, LABEL = 16, 34


def checker(w, h, s=8):
    im = Image.new("RGBA", (w, h), (236, 236, 240, 255))
    d = ImageDraw.Draw(im)
    for y in range(0, h, s):
        for x in range((y // s) % 2 * s, w, 2 * s):
            d.rectangle([x, y, x + s - 1, y + s - 1], fill=(214, 214, 220, 255))
    return im


def font(size):
    for path in ("/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc", "/Library/Fonts/Arial.ttf"):
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default()


def main(argv):
    src = argv[0] if argv else os.path.join(PROJECT, "assets", "splash", "scene")
    out = argv[1] if len(argv) > 1 else os.path.join(PROJECT, "docs", "layers.png")
    doc = json.load(open(os.path.join(src, "layers.json")))
    W, H = doc["size"]
    cw, ch = round(W * SCALE), round(H * SCALE)
    n = len(doc["layers"]) + 1
    sheet = Image.new("RGBA", (PAD + n * (cw + PAD), LABEL + ch + PAD), (255, 255, 255, 255))
    d = ImageDraw.Draw(sheet)
    f = font(18)
    full = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    tiles = []
    for layer in doc["layers"]:
        im = Image.open(os.path.join(src, layer["file"])).convert("RGBA")
        x0, y0 = int(layer["bbox"][0]), int(layer["bbox"][1])
        canvas = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        if layer["role"] in ("sky", "clouds"):
            # the strip repeats sideways: show it where the glass is, as at frame 0
            for k in (-2, -1, 0, 1, 2):
                canvas.paste(im, (x0 + k * im.width, y0))
        else:
            canvas.paste(im, (x0, y0))
        full.alpha_composite(canvas)
        depth = {"sky": "3", "clouds": "2,2", "plane": "1,8", "cabin": "1", "seat": "0,6"}[layer["role"]]
        tiles.append(("%s · глубина %s" % (layer["file"], depth), canvas))
    tiles.append(("вместе (кадр 0)", full))
    for i, (label, canvas) in enumerate(tiles):
        x = PAD + i * (cw + PAD)
        tile = checker(cw, ch)
        tile.alpha_composite(canvas.resize((cw, ch), Image.LANCZOS))
        sheet.paste(tile, (x, LABEL))
        d.text((x, 8), label, fill=(30, 30, 30, 255), font=f)
    sheet.convert("RGB").save(out)
    print(out, sheet.size)


if __name__ == "__main__":
    main(sys.argv[1:])
