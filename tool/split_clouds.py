#!/usr/bin/env python3
"""Splits the sky strip in two depths, so the near clouds pass faster than the far ones.

The cutter (cut_cabin_layers.py) makes the view through the window one strip, `sky.webp`, that
repeats sideways; it drifts as one piece. This tool cuts that strip in two strips with the same
period and the same box, drawn back to front, each at its own distance (SplashSpec.skyDepth,
SplashSpec.cloudDepth), so each drifts at its own speed:

    sky_far.webp       the sky, the wisps, the towering cumulus and the bank on the horizon (RGB)
    clouds_near.webp   the deck of clouds below us, nearest (RGBA)

Only the deck is cut out: a depth estimate (Depth Anything V2 small) tells it from the clouds behind
it with clean edges, while the tower and the bank are as far as the sky to it (a cut there would go
through the clouds). The cut goes along the depth edges between a marker that is surely near and
one that is surely far (watershed), then follows the picture's own edges (guided filter), soft over
a few px. Under the deck the far layer is painted in by LaMa, so when the deck slides on, the bank
and the haze go on under it, not a second copy of the deck's top. Unshifted, the two composite back
to the strip (frame 0 is the picture).

Run it after cut_cabin_layers.py, which writes `sky.webp` and a layers.json with one sky layer:
this tool keeps the strip as build/scene/sky-strip.webp (its source on a later run), writes the two
layers and puts them in layers.json. Previews go to build/preview/clouds_*.png.

Usage: build/.venv/bin/python tool/split_clouds.py
Models (onnxruntime and opencv-contrib in build/.venv):
  build/models/depth_anything_v2_small.onnx
      https://huggingface.co/onnx-community/depth-anything-v2-small/resolve/main/onnx/model.onnx (99 MB)
  build/models/lama_fp32.onnx (see clean_sky.py)
"""
import json
import os
import shutil
import sys

import numpy as np
import scipy.ndimage as ndi
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # also under python -I
import cut_cabin_layers as C  # noqa: E402

OUT = C.DEFAULT_OUT
STRIP = os.path.join(C.PROJECT, "build", "scene", "sky-strip.webp")
PREVIEW = C.DEFAULT_PREVIEW
DEPTH_MODEL = os.path.join(C.PROJECT, "build", "models", "depth_anything_v2_small.onnx")
LAMA_MODEL = os.path.join(C.PROJECT, "build", "models", "lama_fp32.onnx")

FILES = ("sky_far.webp", "clouds_near.webp")

# ---------------------------------------------------------------- near: the deck
DEPTH_IN = (2100, 700)        # the model's input for three periods side by side (multiples of 14)
NEAR_SURE, FAR_SURE = 1.25, 0.75   # relative inverse depth: surely the deck / surely behind it
NEAR_GROW = 2                 # px the cut is grown by: the deck's sunlit rim is inside it
NEAR_EDGE = 5                 # px inside the cut where the edge is decided by colour
TELL_LO, TELL_HI = 10, 30     # deck and background colours this far apart (0..255) tell the edge
NEAR_FAINT = 0.05             # fainter edge pixels are left out
NEAR_TINT = 40                # an edge pixel's colour stays this close to the deck's own (0..255)

# ---------------------------------------------------------------- LaMa under the deck
LAMA = 512
LAMA_ABOVE = 210              # rows of context above the deck's highest point
LAMA_STEP = 400               # windows along the strip (sideways), each LAMA wide
SEAM_DEPTH = 160              # px under the deck's lowest top the seam correction reaches
SEAM_ITERS, SEAM_OMEGA = 700, 1.9   # red-black SOR


def load_strip():
    """The full strip: fresh from the cutter, or kept from an earlier run."""
    with open(os.path.join(OUT, "layers.json")) as fh:
        doc = json.load(fh)
    sky = next(e for e in doc["layers"] if e["role"] == "sky")
    fresh = os.path.join(OUT, "sky.webp")
    if sky["file"] == "sky.webp":
        os.makedirs(os.path.dirname(STRIP), exist_ok=True)
        shutil.copyfile(fresh, STRIP)
        print("strip: %s (fresh from the cutter, kept as %s)" % (fresh, os.path.relpath(STRIP, C.PROJECT)))
    elif not os.path.exists(STRIP):
        raise SystemExit("no strip: run cut_cabin_layers.py first")
    else:
        print("strip: %s" % os.path.relpath(STRIP, C.PROJECT))
    return doc, np.asarray(Image.open(STRIP).convert("RGB")).astype(np.float64)


def depth(strip):
    """Relative inverse depth (larger = nearer), from three periods side by side: no edge at the seam."""
    import onnxruntime as ort

    H, W = strip.shape[:2]
    three = np.concatenate([strip] * 3, axis=1).astype(np.uint8)
    x = np.asarray(Image.fromarray(three).resize(DEPTH_IN, Image.BICUBIC)).astype(np.float32) / 255.0
    x = (x - np.array([0.485, 0.456, 0.406], np.float32)) / np.array([0.229, 0.224, 0.225], np.float32)
    sess = ort.InferenceSession(DEPTH_MODEL)
    y = sess.run(None, {"pixel_values": x.transpose(2, 0, 1)[None]})[0][0]
    y = np.asarray(Image.fromarray(y.astype(np.float32)).resize((3 * W, H), Image.BICUBIC))
    return y[:, W:2 * W].astype(np.float64)


def wrap3(a):
    """Three periods side by side: filters see across the seam."""
    return np.concatenate([a] * 3, axis=1)


def mid3(a, W):
    return a[:, W:2 * W]


def near_mask(d):
    """The deck: cut along the depth edges, solid from its top down, a little generous (its sunlit
    rim belongs to it); [near_alpha] then decides its edge from the colours."""
    import cv2

    H, W = d.shape
    d3 = wrap3(d)
    markers = np.zeros(d3.shape, np.int32)
    markers[d3 < FAR_SURE] = 1
    markers[d3 > NEAR_SURE] = 2
    g = np.clip(d3 / 2.0 * 255, 0, 255).astype(np.uint8)
    ws = cv2.watershed(cv2.merge([g, g, g]), markers)
    near = mid3(ndi.binary_fill_holes(ws == 2), W)
    # solid from its top down: the deck has no window through it to the clouds behind
    top = np.where(near.any(axis=0), near.argmax(axis=0), H)
    near = np.arange(H)[:, None] >= top[None, :]
    near = mid3(ndi.binary_dilation(wrap3(near), iterations=NEAR_GROW), W)
    top = near.argmax(axis=0)
    print("near: top of the deck rows %d..%d" % (top.min(), top.max()))
    return near, top


def near_alpha(strip, behind, near):
    """The deck's alpha: solid deeper than NEAR_EDGE px inside its cut; in that edge band, how far each
    pixel is from what is behind it ([behind]) towards the deck's own colour there (the nearest
    solid pixel's): a sunlit rim stays with its cloud, the clouds behind stay behind. Where the two
    colours are too alike to tell, a ramp across the band."""
    H, W = near.shape
    inner = mid3(ndi.binary_erosion(wrap3(near), iterations=NEAR_EDGE, border_value=1), W)
    dist_in = mid3(ndi.distance_transform_edt(wrap3(near)), W)
    _, (iy, ix) = ndi.distance_transform_edt(~wrap3(inner), return_indices=True)
    own = wrap3(strip)[iy, ix]
    own = mid3(np.stack([ndi.gaussian_filter(own[..., c], 1.0) for c in range(3)], -1), W)
    fb = own - behind
    ob = strip - behind
    n2 = (fb * fb).sum(axis=2)
    proj = np.clip((ob * fb).sum(axis=2) / np.maximum(n2, 1e-6), 0, 1)
    ramp = np.clip(dist_in / NEAR_EDGE, 0, 1)
    w = np.clip((np.sqrt(n2) - TELL_LO) / (TELL_HI - TELL_LO), 0, 1)
    a = w * proj + (1 - w) * ramp
    a[inner] = 1
    a[~near] = 0
    # the projection is noisy pixel to pixel (specks of cloud above the deck): a 3 × 3 median, a
    # touch of blur, and nothing fainter than NEAR_FAINT
    a = mid3(ndi.median_filter(wrap3(a), size=3), W)
    a = mid3(ndi.gaussian_filter(wrap3(a), 0.7), W)
    a[inner] = 1
    a[~near | (a < NEAR_FAINT)] = 0
    return a, own


def lama_under(strip, near, top):
    """The strip with the deck taken out, painted in by LaMa along the strip (windows in turn, each
    sees what the ones before it painted), from LAMA_ABOVE rows above the deck's top down LAMA rows."""
    import onnxruntime as ort

    H, W = strip.shape[:2]
    y0 = max(0, int(top.min()) - LAMA_ABOVE)
    y1 = min(H, y0 + LAMA)
    y0 = y1 - LAMA
    out = strip.copy()
    todo = ndi.binary_dilation(near > 0, iterations=2)
    sess = ort.InferenceSession(LAMA_MODEL)
    starts = list(range(0, W, LAMA_STEP))
    for x0 in starts:
        cols = (x0 + np.arange(LAMA)) % W
        m = todo[y0:y1][:, cols]
        if not m.any():
            continue
        img = out[y0:y1][:, cols] / 255.0
        mf = m.astype(np.float32)[None, None]
        x = (img.transpose(2, 0, 1)[None] * (1 - mf)).astype(np.float32)
        y = sess.run(None, {"image": x, "mask": mf})[0][0].transpose(1, 2, 0)
        assert y.max() > 1.5, "this LaMa export gives 0..255; another one needs its own scale"
        block = out[y0:y1][:, cols]
        block[m] = np.clip(y, 0, 255)[m]
        out[y0:y1, cols] = block
        todo[y0:y1, cols] &= ~m
    # below the window the deck is never off: hold the last painted row (it is never seen)
    out[y1:] = np.where(todo[y1:, :, None], out[y1 - 1][None], out[y1:])
    print("lama: rows %d..%d painted under the deck, %d windows" % (y0, y1, len(starts)))
    return out


def seamless(fill, strip, region, top):
    """[fill] inside [region], shifted so it meets [strip] at the region's edge without a step: the
    difference along the edge, carried in smoothly (a membrane, solved by red-black SOR; periodic
    sideways). Otherwise the painted-in sky has a faint outline where the deck's top was, seen once
    the deck has slid on. Deeper than SEAM_DEPTH px under the deck's top it fades to nothing (never seen)."""
    H, W = region.shape
    y0 = max(0, int(top.min()) - 2)
    y1 = min(H, int(top.max()) + SEAM_DEPTH)
    reg = region[y0:y1].copy()
    reg[-1] = False                                    # the bottom row is fixed at 0: no correction there
    diff = (strip[y0:y1] - fill[y0:y1]) * (~reg)[..., None]
    diff[-1] = 0
    x = diff.copy()
    yy, xx = np.mgrid[0:y1 - y0, 0:W]
    colour = [(reg & ((yy + xx) % 2 == k))[..., None] for k in (0, 1)]
    for _ in range(SEAM_ITERS):
        for c in colour:
            up = np.concatenate([x[:1], x[:-1]], axis=0)
            down = np.concatenate([x[1:], x[-1:]], axis=0)
            avg = (up + down + np.roll(x, 1, axis=1) + np.roll(x, -1, axis=1)) / 4
            x = np.where(c, x + SEAM_OMEGA * (avg - x), x)
    out = fill.copy()
    out[y0:y1] = np.where(reg[..., None], fill[y0:y1] + x, fill[y0:y1])
    edge = np.abs(x[reg[..., 0] if reg.ndim == 3 else reg]).max() if reg.any() else 0
    print("seam: rows %d..%d, largest shift %.1f levels" % (y0, y1, edge))
    return np.clip(out, 0, 255)


def unmix(observed, alpha, behind):
    """The colour of a layer that, at [alpha] over [behind], gives [observed]."""
    a = alpha[..., None]
    f = (observed - (1 - a) * behind) / np.maximum(a, 1e-6)
    return np.where(a > 0.004, np.clip(f, 0, 255), behind)


def bleed(rgb, alpha):
    """Colours of the fully transparent pixels from the nearest visible ones (no dark fringe when the
    picture is scaled, and smaller files)."""
    seen = alpha > 0.004
    if seen.all() or not seen.any():
        return rgb
    _, (iy, ix) = ndi.distance_transform_edt(~seen, return_indices=True)
    return np.where(seen[..., None], rgb, rgb[iy, ix])


def main():
    os.makedirs(PREVIEW, exist_ok=True)
    doc, strip = load_strip()
    H, W = strip.shape[:2]
    sky_entry = next(e for e in doc["layers"] if e["role"] == "sky")
    if sky_entry["period"] != W:
        raise SystemExit("the strip is %d px wide, the period is %s" % (W, sky_entry["period"]))

    d = depth(strip)
    near, top = near_mask(d)
    far = lama_under(strip, near, top)                  # what is behind the deck
    far = seamless(far, strip, near, top)               # LaMa's colours meet the picture's at the cut
    far = np.where(near[..., None], far, strip)         # LaMa saw a margin; outside the deck, the picture
    a_near, own = near_alpha(strip, far, near)
    # the edge's colour from the picture, but kept near the deck's own: a faint edge pixel whose
    # unmixed colour is far off (white specks, odd tints) would show as a speck over other clouds;
    # frame 0 is then off by a few levels there, on the deck's rim only
    f_near = np.clip(unmix(strip, a_near, far), own - NEAR_TINT, own + NEAR_TINT)

    # check: unshifted, the two give the strip back
    comp = f_near * a_near[..., None] + far * (1 - a_near[..., None])
    err = np.abs(comp - strip).max(axis=2)
    print("composite vs strip: mean %.3f, p99.9 %.2f, max %.1f (of 255)" % (err.mean(), np.percentile(err, 99.9), err.max()))
    Image.fromarray(np.clip(err * 8, 0, 255).astype(np.uint8)).save(os.path.join(PREVIEW, "clouds_diff_x8.png"))

    for old in os.listdir(OUT):                        # an earlier split's layers
        if old.startswith(("clouds_", "sky_far")):
            os.remove(os.path.join(OUT, old))
    layers = [
        ("sky_far.webp", far, None),
        ("clouds_near.webp", bleed(f_near, a_near), a_near),
    ]
    for name, rgb, a in layers:
        path = os.path.join(OUT, name)
        if a is None:
            Image.fromarray(np.clip(np.round(rgb), 0, 255).astype(np.uint8)).save(path, "WEBP", **C.WEBP)
        else:
            Image.fromarray(C.to_rgba(rgb, a)).save(path, "WEBP", **C.WEBP)
        print("%-18s %7.1f KB" % (name, os.path.getsize(path) / 1024))
    fresh = os.path.join(OUT, "sky.webp")
    if os.path.exists(fresh):
        os.remove(fresh)

    box, period = sky_entry["bbox"], sky_entry["period"]
    rest = [e for e in doc["layers"] if e["role"] not in ("sky", "clouds")]
    doc["layers"] = [
        {"file": "sky_far.webp", "role": "sky", "bbox": box, "period": period},
        {"file": "clouds_near.webp", "role": "clouds", "bbox": box, "period": period},
    ] + rest
    with open(os.path.join(OUT, "layers.json"), "w") as fh:
        json.dump(doc, fh, indent=2)
        fh.write("\n")
    previews(layers, H, W)


def previews(layers, H, W):
    """Each layer on magenta, and the three shifted against each other as they will drift."""
    os.makedirs(PREVIEW, exist_ok=True)
    ims = []
    for name, rgb, a in layers:
        a = np.ones((H, W)) if a is None else a
        ims.append((rgb, a))
        on = rgb * a[..., None] + np.array([255, 0, 255]) * (1 - a[..., None])
        Image.fromarray(np.clip(on, 0, 255).astype(np.uint8)).save(os.path.join(PREVIEW, "clouds_" + name.replace(".webp", ".png")))

    def compose(shifts):
        out = np.zeros((H, W, 3))
        for (rgb, a), s in zip(ims, shifts):
            rgb = np.roll(rgb, -s, axis=1)
            a = np.roll(a, -s, axis=1)
            out = rgb * a[..., None] + out * (1 - a[..., None])
        return out

    # far : near = 1 / depth (3.0 : 2.2); the far layer moved by s
    rows = []
    for s in (0, 60, 160, 400):
        rows.append(compose((s, round(s * 3.0 / 2.2)))[180:900])
    Image.fromarray(np.clip(np.concatenate(rows, axis=0), 0, 255).astype(np.uint8)).save(
        os.path.join(PREVIEW, "clouds_shifted.png"))
    print("previews: %s/clouds_*.png" % os.path.relpath(PREVIEW, C.PROJECT))


if __name__ == "__main__":
    main()
