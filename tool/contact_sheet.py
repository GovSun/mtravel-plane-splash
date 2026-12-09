"""Contact sheet of the storyboard PNGs: python3 tool/contact_sheet.py build/storyboard out.png [cols]"""
import sys, glob, os
from PIL import Image, ImageDraw, ImageFont
src, out = sys.argv[1], sys.argv[2]
cols = int(sys.argv[3]) if len(sys.argv) > 3 else 6
files = sorted(glob.glob(os.path.join(src, '*.png')))
w, h = 262, 568
pad, label = 12, 34
rows = (len(files) + cols - 1) // cols
sheet = Image.new('RGB', (cols * (w + pad) + pad, rows * (h + label + pad) + pad), 'white')
d = ImageDraw.Draw(sheet)
try:
    font = ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial.ttf', 18)
except OSError:
    font = ImageFont.load_default()
for i, f in enumerate(files):
    im = Image.open(f).convert('RGB').resize((w, h), Image.LANCZOS)
    x = pad + (i % cols) * (w + pad)
    y = pad + (i // cols) * (h + label + pad)
    d.text((x, y + 4), os.path.basename(f)[:-4], fill='black', font=font)
    sheet.paste(im, (x, y + label))
sheet.save(out)
print(out, sheet.size)
