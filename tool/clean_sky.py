#!/usr/bin/env python3
"""The sky behind the paper plane, painted in by LaMa (art/cabin-sky.png), once per new art.

The art has the plane baked into the sky; the plane becomes its own layer and flies off, so the sky
must go on under it. Quilting from the picture's own sky left smeared, patchy clouds there, and the
camera looks right at that spot when the plane has gone. LaMa (big-lama, ONNX export) paints real
clouds instead. It sees the whole open window, scaled to its 512 × 512 input, so the new clouds
continue the ones around them.

Output: an RGBA crop of the working-size art (cut_cabin_layers.WORK_W) at CLEAN_SKY_AT. Its alpha
is the region painted in: the plane's hole, then fading out over the GROW px round it, so the new
clouds blend into the picture's own with no edge. Elsewhere the crop keeps the art's pixels (the
cutter checks them against the art, to catch a crop made from another picture). The cutter pastes
it over the art before it builds the sky, so it needs no model itself.

Usage: build/.venv/bin/python tool/clean_sky.py [MODEL]
Model: https://huggingface.co/Carve/LaMa-ONNX/resolve/main/lama_fp32.onnx (208 MB), default
build/models/lama_fp32.onnx; needs `pip install onnxruntime` in build/.venv.
"""
import os
import sys

import numpy as np
import scipy.ndimage as ndi
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # also under python -I
import cut_cabin_layers as C  # noqa: E402

MODEL = os.path.join(C.PROJECT, "build", "models", "lama_fp32.onnx")
SIDE = 690       # the open window, art px at working size, square: rows CLEAN_SKY_AT[1]..+SIDE
GROW = 4         # px round the hole also painted in: no trace of the plane's edge is left
SKY_INSET = 6    # px of the glass rim not shown to LaMa as sky (the light rim is the window's)


def main(argv):
    import onnxruntime as ort

    model = argv[0] if argv else MODEL
    src = Image.open(C.DEFAULT_SRC).convert("RGB")
    img = src.resize((C.WORK_W, round(src.height * C.WORK_W / src.width)), Image.LANCZOS)
    W, H = img.size
    rgb = np.asarray(img).astype(np.float64)
    g = C.GLASS
    inside, _, _ = C.glass_masks(g, H, W)
    shade, _ = C.make_shade(rgb, g, inside, H, W)
    _, hole, _, _ = C.make_plane(H, W)
    paint = ndi.binary_dilation(hole, iterations=GROW)
    sky = ndi.binary_erosion((inside > 0.999) & (shade < 0.001), iterations=SKY_INSET)

    x0, y0 = C.CLEAN_SKY_AT
    box = (slice(y0, y0 + SIDE), slice(x0, x0 + SIDE))
    # LaMa fills what is masked: the hole, and whatever in the square is not sky (frame, shade)
    mask = Image.fromarray(((paint | ~sky)[box] * 255).astype(np.uint8)).resize((512, 512), Image.BILINEAR)
    crop = Image.fromarray(rgb[box].astype(np.uint8)).resize((512, 512), Image.LANCZOS)
    m = (np.asarray(mask) > 20).astype(np.float32)[None, None]
    x = (np.asarray(crop, np.float32) / 255.0).transpose(2, 0, 1)[None] * (1 - m)
    sess = ort.InferenceSession(model)
    y = sess.run(None, {"image": x, "mask": m})[0][0].transpose(1, 2, 0)
    assert y.max() > 1.5, "this LaMa export gives 0..255; another one needs its own scale"
    y = np.clip(np.rint(y), 0, 255)
    out = np.asarray(Image.fromarray(y.astype(np.uint8)).resize((SIDE, SIDE), Image.LANCZOS)).astype(np.float64)

    # all LaMa over the hole, then a linear fade to the picture over the ring round it
    dist = ndi.distance_transform_edt(~hole[box])
    alpha = np.clip((GROW + 1 - dist) / GROW, 0, 1) * paint[box]
    rgba = np.dstack([np.where(alpha[..., None] > 0, out, rgb[box]), np.rint(alpha * 255)])
    path = os.path.join(C.PROJECT, C.CLEAN_SKY)
    Image.fromarray(rgba.astype(np.uint8)).save(path)
    print("%s: %d px painted in, at %s" % (path, int(paint.sum()), (x0, y0)))


if __name__ == "__main__":
    main(sys.argv[1:])
