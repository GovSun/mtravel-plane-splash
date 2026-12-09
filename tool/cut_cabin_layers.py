#!/usr/bin/env python3
"""Cut the cabin picture (art/cabin.png) into 2.5D parallax layers for PlaneSplash.

Usage:
    python3 tool/cut_cabin_layers.py [SRC] [OUT_DIR] [--preview PREVIEW_DIR]

Defaults: art/cabin.png -> assets/splash/scene/, previews -> build/preview/.
(The picture: Figma «Выходные» 5532:61511, 937 x 1678.)

The picture is scaled to WORK_W px wide first; every number below is in those working px.

Layers (back to front, each saved cropped to its box, WebP):
    sky.webp    (then split by split_clouds.py into sky_far.webp and clouds_near.webp, for parallax)
                the view through the window as a strip that repeats sideways without a seam, so the
                clouds can drift for as long as the data loads. Inside the glass it is the picture
                itself (frame 0 is unchanged); the rest of the period is new sky quilted from
                patches of the picture's own sky, joined along min-cut seams and evened out in the
                gradient domain (no steps of light), on a ring, so the end runs into the start. The
                paper plane is not in it: the sky behind it is painted in by LaMa (tool/clean_sky.py,
                art/cabin-sky.png), or quilted like the rest if that file is missing.
    plane.webp  the paper plane in the window (it floats, then flies off behind the frame)
    cabin.webp  wall, window frame and the shade (pulled half down, it does not move), the glass
                cut out, the seats removed and the wall filled in
    seat_right.webp  our seat with its headrest and cushion (the seat in front, at the very left,
                is never on screen: it stays on the cabin)
"""
import json
import os
import sys

import time

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage as ndi
from scipy.fft import dct, fft, idct, ifft
from scipy.signal import fftconvolve
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import breadth_first_order, maximum_flow

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.dirname(HERE)
DEFAULT_SRC = os.path.join(PROJECT, "art", "cabin.png")
DEFAULT_OUT = os.path.join(PROJECT, "assets", "splash", "scene")
DEFAULT_PREVIEW = os.path.join(PROJECT, "build", "preview")

WORK_W = 1440                 # working width; height follows the picture (937 x 1678 -> 1440 x 2579)
WEBP = dict(quality=90, alpha_quality=100, method=6)

# ---------------------------------------------------------------- glass opening
# Superellipse ends (exponent N) on straight sides, fitted to the edge (rms 1 px): the frame round
# the glass is light blue at the top and white lower down, the shade and the sky are saturated.
GLASS = dict(cx=721.7, A=281.3, y_top=1276.7, y_bot=1539.6, B=285.6, N=2.22)
GLASS_GROW = 1.5              # the cut is this much outside the edge: no static cloud is left on the wall

# ---------------------------------------------------------------- shade
LIP_BAND = (1050, 1150)       # the white lip of the shade is searched in these rows
LIP_BELOW = 5.0               # px under the brightest row of the lip that still belong to the shade
                              # (its thin shadow line on the sky, which must not travel with the clouds)

# ---------------------------------------------------------------- sky strip
GAP = 480                     # px of new sky per period (period = this + the glass width)
PATCH, STEP = 128, 72         # quilting: patch size and grid step (overlap = the difference)
Y_DEV = 48                    # a patch comes from at most this many rows higher or lower
SRC_LIP_PAD = 18              # patches are not taken this close under the shade's lip
SRC_RIM = 6                   # nor this close to the edge of the known sky
SEED = 7                      # the quilting picks among equally good patches at random
REUSE = 0.6                   # a patch costs this much more per earlier use of the same place
SCREEN = 6e-4                 # pull of the quilted colours in the gradient-domain smoothing
EDGE_TRIM = 12                # px of the glass rim not taken as sky (a light rim line, part of the window)
GLOW_TOP, GLOW_LOW, GLOW_END = 0.045, 0.105, 64.0   # glass edge glow: veil strength top / low, px wide
RIM_W = 10.0                  # the glass's own hazy rim (EDGE_TRIM): kept from the picture on the cabin,
                              # fading out over this many px inward; the sky slides in under it
MARGIN_TOP, MARGIN_BOT = 150, 150   # sky above the highest visible row and below the glass (parallax)
TOP_CALM = 30                 # rows above the highest visible one are a plain gradient from here up
SKY_EVEN = 60                 # px over which the clear sky's light is evened out sideways (outside the glass)

# ---------------------------------------------------------------- seats
SEAT_MIN_B, SEAT_MIN_BR = 240, 105    # seat fabric: blue channel near max, much bluer than red
SEAT_DARK = (40, 110, 80)             # the seat's shaded body: red below, blue above, blue − green above
# Zones (working px) that hold each seat and none of the window frame: the seat is the zone minus
# the wall that reaches into it from the zone's wall side.
ZONE_RIGHT = [(1440, 780), (1301, 800), (1216, 860), (1157, 940), (1155, 1220), (1206, 1272), (1151, 1510),
              (1086, 1740), (1016, 1970), (936, 2275), (801, 2307), (501, 2272), (301, 2262), (151, 2272),
              (61, 2370), (11, 2490), (0, 2579), (1440, 2579)]
SEAT_RIM = 1.5                        # px added outside the traced edge (the lit rim of the fabric)
# Our seat's back: its edge is a lit rim (a bright line with a dark outline), and the wall beside it
# is as blue as the fabric, so colour alone takes a strip of wall into the seat and leaves the rim
# on the wall; as the camera sways the two then part. The rim's peak at these rows (art px; the tracer finds
# it within ±6 px); beside the headrest the seat starts at its first green pixel.
SEAT_EDGE = [(1315, 1254), (1311, 1310), (1275, 1410), (1235, 1510), (1197, 1610), (1159, 1710), (1121, 1810),
             (1083, 1910), (1043, 2010), (1008, 2110), (978, 2210), (961, 2310)]   # below: the strap on the cushion
HEADREST_ROWS = (890, 1254)
BACK_TOP_ROWS = (826, 905)            # the back's top above the headrest: its edge is a white line of light
BACK_TOP_X = 1290                     # (fabric, it goes with the seat), searched right of this
SEAT_EDGE_BAND = 150                  # px left of the limit it rules (the widest wall strip is ≈ 100)
BUCKLE_BOX = (681, 2410, 831, 2530)   # silver buckle: low saturation, bright
WALL_HALO = 4                         # the wall is filled this far under the seats

# ---------------------------------------------------------------- paper plane
# Its outline, traced on the picture (straight paper edges fitted to the colour edge, rms ≤ 0.4 px;
# the far wing's left edge, over a cloud, by eye): near wing tip, where the far wing meets it, far
# wing tip, the nose (two tips, the far wing's first), flap corner, flap/keel joint, keel corner,
# wing/keel joint. The far wing is a pale sheet, opaque: it goes with the plane.
PLANE = [(529.1, 1411.6), (608.0, 1403.7), (620.0, 1361.8), (926.3, 1372.5), (927.5, 1375.5), (935.0, 1376.2),
         (662.0, 1552.3), (641.6, 1527.9), (597.2, 1552.8), (592.9, 1471.7)]
PLANE_TAIL, PLANE_NOSE = (592.9, 1471.7), (935.0, 1376.2)   # its heading: along the keel's fold
PLANE_SOFT = 0.6              # px: its edge as soft as the picture's (937 px wide, scaled up)
PLANE_HOLE = 3                # px round it that the sky fills in (not the plane's edge blur on it)
CLEAN_SKY = os.path.join("art", "cabin-sky.png")  # the sky under the plane, painted in by LaMa
CLEAN_SKY_AT = (440, 1140)    # (tool/clean_sky.py); where its crop sits on the working-size art


# ================================================================ helpers
def glass_dist(g, x, y, grow=0.0):
    """Negative inside the glass, in px (approximately), for continuous pixel coordinates."""
    A = g["A"] + grow
    B = g["B"] + grow
    dx = np.abs(x - g["cx"]) / A
    yy = np.where(y < g["y_top"], (g["y_top"] - y) / B, np.where(y > g["y_bot"], (y - g["y_bot"]) / B, 0.0))
    r = (dx ** g["N"] + yy ** g["N"]) ** (1.0 / g["N"])
    return (r - 1.0) * min(A, B)


def glow_alpha(g, x, y, lip):
    """The light along the inside of the glass edge, as a white veil (alpha): it belongs to the
    window, so it stays on the cabin layer while the sky moves under it. Measured on the picture:
    ~5 % near the top, ~10 % lower down, flat 5-18 px from the edge, gone at 64 px."""
    d = -glass_dist(g, x, y)
    f = np.where(d < 5, 0.6 + 0.08 * np.clip(d, 0, 5), np.clip((GLOW_END - d) / (GLOW_END - 18.0), 0, 1))
    f = np.where(d < 18, np.minimum(f, 1.0), f) * (d > -GLASS_GROW - 1)
    s_y = np.interp(y, [1300.0, 1420.0], [GLOW_TOP, GLOW_LOW])
    below_lip = np.clip((y - (lip(x) + LIP_BELOW)) / 4.0, 0, 1)  # the shade has its own light
    return np.clip(f * s_y * below_lip, 0, 1)


def coverage(fn, H, W, box=None, ss=4):
    """Anti-aliased coverage of fn(x, y) -> bool by supersampling (only inside box, if given)."""
    out = np.zeros((H, W))
    x0, y0, x1, y1 = box if box else (0, 0, W, H)
    yy, xx = np.mgrid[y0 * ss:y1 * ss, x0 * ss:x1 * ss]
    inside = fn((xx + 0.5) / ss, (yy + 0.5) / ss)
    out[y0:y1, x0:x1] = inside.reshape(y1 - y0, ss, x1 - x0, ss).mean(axis=(1, 3))
    return out


def _diffuse(vals, known, sigmas=(1, 2, 4, 8, 16, 32, 64), max_rounds=200):
    H, W, C = vals.shape
    out = vals.copy()
    filled = known.copy()
    rounds = 0
    while not filled.all() and rounds < max_rounds:
        for s in sigmas:
            k = filled.astype(np.float64)
            den = ndi.gaussian_filter(k, s, mode="nearest")
            num = np.stack([ndi.gaussian_filter(out[..., c] * k, s, mode="nearest") for c in range(C)], -1)
            ok = (~filled) & (den > 1e-4)
            out[ok] = num[ok] / den[ok][:, None]
            filled |= ok
            if filled.all():
                break
        rounds += 1
    return out


def fill_unknown(rgb, known, f=4):
    """Fill rgb where known is False with a smooth continuation of its known neighbours."""
    H, W, C = rgb.shape
    ph, pw = (-H) % f, (-W) % f
    rp = np.pad(rgb.astype(np.float64), ((0, ph), (0, pw), (0, 0)), mode="edge")
    kp = np.pad(known.astype(np.float64), ((0, ph), (0, pw)))
    h2, w2 = rp.shape[0] // f, rp.shape[1] // f
    ks = kp.reshape(h2, f, w2, f).mean(axis=(1, 3))
    nums = (rp * kp[..., None]).reshape(h2, f, w2, f, C).sum(axis=(1, 3))
    vs = nums / np.maximum(ks * f * f, 1e-9)[..., None]
    vs = _diffuse(vs, ks > 0.0)
    up = ndi.zoom(vs, (f, f, 1), order=1, mode="nearest")[:H, :W]
    out = rgb.astype(np.float64).copy()
    out[~known] = up[~known]
    return out


def decontaminate(rgb, alpha, thr=0.97):
    """Colours of semi-transparent edge pixels from the opaque inside (no fringe of the background)."""
    known = alpha >= thr
    if known.all():
        return rgb
    filled = fill_unknown(rgb, known)
    out = rgb.astype(np.float64).copy()
    out[~known] = filled[~known]
    return out


def to_rgba(rgb, alpha):
    arr = np.zeros(rgb.shape[:2] + (4,), np.uint8)
    arr[..., :3] = np.clip(np.round(rgb), 0, 255).astype(np.uint8)
    arr[..., 3] = np.round(np.clip(alpha, 0, 1) * 255).astype(np.uint8)
    return arr


def alpha_bbox(alpha):
    ys, xs = np.nonzero(alpha > 0.004)
    return [int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1]


def _corr(img, ker):
    """Valid-mode cross-correlation of img (h, w) with ker (b, b)."""
    return fftconvolve(img, ker[::-1, ::-1], mode="valid")


def _mincut_new(d, forced_old, forced_new):
    """Min-cut labelling of a window: True where the new patch is used. d is the per-pixel
    mismatch between what is there and the patch (0 where nothing is there yet)."""
    h, w = d.shape
    n = h * w
    S, T = n, n + 1
    idx = np.arange(n).reshape(h, w)
    big = 10 ** 9
    cost = np.round(d * 4).astype(np.int64) + 1
    empty = forced_new                          # nothing there yet: no mismatch of its own
    rows, cols, caps = [], [], []
    for a, b, ca, cb, ea, eb in ((idx[:, :-1], idx[:, 1:], cost[:, :-1], cost[:, 1:], empty[:, :-1], empty[:, 1:]),
                                 (idx[:-1, :], idx[1:, :], cost[:-1, :], cost[1:, :], empty[:-1, :], empty[1:, :])):
        # a cut next to an empty pixel costs its filled side twice: no cheap cut along the edge
        # of what is filled (that would leave straight seams on the patch grid)
        c = np.where(ea, 2 * cb, np.where(eb, 2 * ca, ca + cb)).ravel()
        rows += [a.ravel(), b.ravel()]
        cols += [b.ravel(), a.ravel()]
        caps += [c, c]
    fo, fn = idx[forced_old], idx[forced_new]
    rows += [np.full(fo.size, S), fn]
    cols += [fo, np.full(fn.size, T)]
    caps += [np.full(fo.size, big), np.full(fn.size, big)]
    g = csr_matrix((np.concatenate(caps).astype(np.int32), (np.concatenate(rows), np.concatenate(cols))),
                   shape=(n + 2, n + 2))
    g.sum_duplicates()
    resid = g - maximum_flow(g, S, T, method="dinic").flow
    resid.data = (resid.data > 0).astype(np.int32)
    resid.eliminate_zeros()
    old = np.zeros(n + 2, bool)
    old[breadth_first_order(resid, S, directed=True, return_predecessors=False)] = True
    return ~old[:n].reshape(h, w)


def quilt(src, src_ok, canvas, filled, smap):
    """Fill the canvas (h, P, 3) where `filled` is False with PATCH-sized pieces of src taken where
    src_ok, each joined to what is there along a min-cut seam; the canvas is a ring (x mod P).
    Filled pixels are never replaced. smap (h, P, 2) gets the source row/column of every pixel."""
    rng = np.random.default_rng(SEED)
    B = PATCH
    h, P = filled.shape
    canvas, filled, smap, keep = canvas.copy(), filled.copy(), smap.copy(), filled.copy()
    okc = _corr(src_ok.astype(np.float64), np.ones((B, B))) > B * B - 0.5   # patch corners
    ys_ok = np.nonzero(okc.any(axis=1))[0]
    y_lo, y_hi = int(ys_ok.min()), int(ys_ok.max())
    usage = np.zeros(okc.shape)
    src2 = (src ** 2).sum(axis=2)
    ys = list(range(0, h - B + 1, STEP))
    if ys[-1] != h - B:
        ys.append(h - B)
    todo = {(x, y) for x in range(0, P, STEP) for y in ys}
    border = np.zeros((B, B), bool)
    border[0, :] = border[-1, :] = border[:, 0] = border[:, -1] = True
    gy, gx = np.mgrid[0:B, 0:B]
    t0, done = time.time(), 0
    while todo:
        # the window that is most filled already: the sky grows out of what is known
        (x, y), f = max(((xy, filled[xy[1]:xy[1] + B][:, np.arange(xy[0], xy[0] + B) % P].mean()) for xy in todo),
                        key=lambda e: e[1])
        todo.discard((x, y))
        if f >= 0.999:
            continue
        wx = np.arange(x, x + B) % P
        T = canvas[y:y + B][:, wx]
        M = filled[y:y + B][:, wx].astype(np.float64)
        # a patch from about the same height; beside the paper plane the clear strips of sky are
        # narrower than a patch, so the band of rows widens until there is one
        dev = Y_DEV
        while True:
            a = int(np.clip(y - dev, y_lo, max(y_lo, y_hi - 2 * dev)))
            b = min(a + 2 * dev, y_hi)
            if okc[a:b + 1].any() or dev > h:
                break
            dev *= 2
        band = src[a:b + B]
        cost = _corr(src2[a:b + B], M) + (M[..., None] * T ** 2).sum()
        for ch in range(3):
            cost -= 2 * _corr(band[..., ch], M * T[..., ch])
        cost = cost / max(M.sum(), 1.0)
        cost = np.where(okc[a:b + 1], cost * (1.0 + REUSE * usage[a:b + 1]) + 1.0, np.inf)
        if not np.isfinite(cost.min()):
            raise RuntimeError("quilt: no whole patch of known sky near row %d" % y)
        cand = np.argwhere(cost <= cost.min() * 1.12 + 1.0)
        cy, sx = cand[rng.integers(len(cand))]
        sy = a + cy
        usage[max(0, sy - B // 2):sy + B // 2, max(0, sx - B // 2):sx + B // 2] += 1
        Pn = src[sy:sy + B, sx:sx + B]
        Mb = M > 0.5
        kp = keep[y:y + B][:, wx]
        d = np.where(Mb, np.sqrt(((Pn - T) ** 2).sum(axis=2)), 0.0)
        use_new = _mincut_new(d, kp | (border & Mb), ~Mb)
        w = ndi.gaussian_filter(use_new.astype(np.float64), 1.2)
        w = np.where(kp, 0.0, np.where(Mb, w, 1.0))[..., None]
        sub = canvas[y:y + B]
        sub[:, wx] = T * (1 - w) + Pn * w
        msub = smap[y:y + B]
        cur = msub[:, wx]
        cur[use_new] = np.stack([sy + gy, sx + gx], -1)[use_new]
        msub[:, wx] = cur
        fsub = filled[y:y + B]
        fsub[:, wx] = True
        done += 1
    print("sky: %d patches quilted in %.0f s" % (done, time.time() - t0))
    if not filled.all():
        raise RuntimeError("quilt: %d pixels left unfilled" % (~filled).sum())
    return canvas, smap


def poisson_ring(src, src_sky, smap, known, F):
    """Rebuild the canvas from the gradients of its sources (across a seam: the mean of what each
    side would continue with), held loosely to the quilted colours (screened Poisson: steps of light
    at the seams spread over ~1/sqrt(SCREEN) px, nothing drifts far), periodic sideways; then bend
    it smoothly so `known` is exactly F. A side's continuation counts only if it lands on sky
    (src_sky): next to the glass rim it would bring the rim's light in as a false edge."""
    h, P = known.shape
    hs, ws = src.shape[:2]
    sy, sx = smap[..., 0], smap[..., 1]

    def at(yy, xx):
        return src[np.clip(yy, 0, hs - 1), np.clip(xx, 0, ws - 1)]

    def sky(yy, xx):
        inb = (yy >= 0) & (yy < hs) & (xx >= 0) & (xx < ws)
        return inb & src_sky[np.clip(yy, 0, hs - 1), np.clip(xx, 0, ws - 1)]

    def grad(axis):
        dy, dx = (0, 1) if axis == 1 else (1, 0)
        qy, qx = np.roll(sy, -1, axis=axis), np.roll(sx, -1, axis=axis)
        same = (qy == sy + dy) & (qx == sx + dx)
        okp = sky(sy, sx) & sky(sy + dy, sx + dx)
        okq = sky(qy, qx) & sky(qy - dy, qx - dx)
        gp = np.where(okp[..., None], at(sy + dy, sx + dx) - at(sy, sx), 0.0)
        gq = np.where(okq[..., None], at(qy, qx) - at(qy - dy, qx - dx), 0.0)
        g_seam = (gp + gq) / np.maximum(okp.astype(float) + okq, 1)[..., None]
        g = np.where(same[..., None], at(qy, qx) - at(sy, sx), g_seam)
        if axis == 0:
            g[-1] = 0.0
        return g

    gx, gy = grad(1), grad(0)
    div = (gx - np.roll(gx, 1, axis=1)) + (gy - np.vstack([np.zeros((1, P, 3)), gy[:-1]]))
    lam = (2 * np.cos(np.pi * np.arange(h) / h) - 2)[:, None] + (2 * np.cos(2 * np.pi * np.arange(P) / P) - 2)[None, :]
    lam = lam - SCREEN
    out = np.zeros((h, P, 3))
    for c in range(3):
        rhs = div[..., c] - SCREEN * F[..., c]
        X = dct(fft(rhs, axis=1), type=2, axis=0, norm="ortho") / lam
        out[..., c] = ifft(idct(X, type=2, axis=0, norm="ortho"), axis=1).real
    D = np.where(known[..., None], F - out, 0.0)
    Di = fill_unknown(np.concatenate([D] * 3, axis=1), np.concatenate([known] * 3, axis=1))[:, P:2 * P]
    res = out + Di
    res[known] = F[known]
    return res


# ================================================================ layers
def glass_masks(g, H, W):
    box = (int(g["cx"] - g["A"] - 8), int(g["y_top"] - g["B"] - 8), int(g["cx"] + g["A"] + 9), int(g["y_bot"] + g["B"] + 9))
    inside = coverage(lambda x, y: glass_dist(g, x, y) < 0, H, W, box)
    cut = coverage(lambda x, y: glass_dist(g, x, y, GLASS_GROW) < 0, H, W, box)
    return inside, cut, box


def trace_lip(rgb, g, inside):
    """Row of the shade's white lip for every column (a parabola fitted beside the handle)."""
    lum = ndi.gaussian_filter(rgb.mean(axis=2), 0.8)
    y0, y1 = LIP_BAND
    xs, ys = [], []
    for x in range(int(g["cx"] - g["A"]) + 4, int(g["cx"] + g["A"]) - 4):
        if not 152 < abs(x - g["cx"]) < 200:
            continue                                   # the handle is on the lip in the middle
        col = np.where(inside[y0:y1, x] > 0.999, lum[y0:y1, x], -1.0)   # only inside the glass
        if col.max() < 180:
            continue                                   # no clear white line in this column
        xs.append(x)
        ys.append(y0 + int(np.argmax(col)))
    xs, ys = np.array(xs, float), np.array(ys, float)
    # symmetric parabola y = c0 - K dx^2, refitted without the outliers
    keep = np.ones(len(xs), bool)
    for _ in range(4):
        M = np.stack([np.ones(keep.sum()), -(xs[keep] - g["cx"]) ** 2], 1)
        c0, K = np.linalg.lstsq(M, ys[keep], rcond=None)[0]
        res = ys - (c0 - K * (xs - g["cx"]) ** 2)
        keep = np.abs(res) < 3
    c = np.array([-K, 0.0, c0])
    rms = np.sqrt(np.mean(res[keep] ** 2))
    print("lip: y(cx) = %.1f, y(cx±200) = %.1f, rms %.2f px over %d columns (of those found)"
          % (np.polyval(c, 0), np.polyval(c, 200), rms, int(keep.sum())))
    return lambda x: np.polyval(c, x - g["cx"])


def make_shade(rgb, g, inside, H, W):
    """Coverage of the shade (inside the glass, above its lip) and the lip's curve."""
    lip = trace_lip(rgb, g, inside)
    box = (int(g["cx"] - g["A"] - 4), int(g["y_top"] - g["B"] - 4), int(g["cx"] + g["A"] + 5), LIP_BAND[1] + 8)
    above = coverage(lambda x, y: y < lip(x) + LIP_BELOW, H, W, box)
    return above, lip


def even_clear_sky(strip, known):
    """Patches of clear sky from different places differ by a few levels of light; the gradient
    step leaves them as faint panels. Even the clear sky's light out sideways (its own pixels only,
    so no cloud bleeds in), not on the picture's own sky (frame 0) and fading in away from it."""
    h, P = known.shape
    blue = strip[..., 2] - strip[..., 0]
    calm = ndi.gaussian_filter(np.abs(ndi.laplace(strip.mean(axis=2))), 2, mode="wrap") < 1.5
    m = ((blue > 150) & calm).astype(np.float64)
    m = ndi.gaussian_filter(ndi.binary_erosion(m > 0.5, iterations=3).astype(np.float64), 2, mode="wrap")

    def nblur(img, sy, sx):
        num = ndi.gaussian_filter(img * m[..., None], (sy, sx, 0), mode="wrap")
        den = ndi.gaussian_filter(m, (sy, sx), mode="wrap")[..., None]
        return num / np.maximum(den, 1e-3)

    local = nblur(strip, 6, 6)
    wide = nblur(strip, 6, SKY_EVEN)
    away = 1.0 - ndi.gaussian_filter(known.astype(np.float64), 12, mode="wrap")
    w = (m * np.clip(away * 1.5, 0, 1))[..., None]
    return strip + w * (wide - local)


def make_sky(rgb, g, inside, shade, lip, hole, H, W):
    """The view as a strip that repeats sideways; returns (strip, art box at t = 0, period). Where
    `hole` is (the paper plane) the sky is not known: it is quilted like the rest."""
    gl, gr = int(np.floor(g["cx"] - g["A"])), int(np.ceil(g["cx"] + g["A"]))
    gb = int(np.ceil(g["y_bot"] + g["B"]))
    # the highest row of sky ever seen at rest (the shade hides the rest)
    open_ = (inside > 0.5) & (shade < 0.5)
    first = np.where(open_[:, gl:gr].any(axis=0), open_[:, gl:gr].argmax(axis=0), H)
    y_vis = int(first.min())
    top, bot = y_vis - MARGIN_TOP, gb + MARGIN_BOT
    V, hh = gr - gl, bot - top
    P = GAP + V

    # F: the sky over the glass. Known: the glass minus the shade, a few px in from the edge (the
    # rim of the glass is lighter: it belongs to the window, not the sky).
    known = (inside > 0.999) & (shade < 0.001) & ~hole
    known &= ndi.binary_erosion(inside > 0.5, iterations=EDGE_TRIM)
    F = rgb[top:bot, gl:gr].copy()
    k = known[top:bot, gl:gr].copy()
    yy, xx = np.mgrid[0:hh, 0:V]
    # The glass is lighter along its edge (glow_alpha): it belongs to the window and is put back on
    # the cabin layer; the sky under it is taken without it, or the glow would travel with the clouds.
    a = glow_alpha(g, xx + gl + 0.5, yy + top + 0.5, lip)[..., None]
    F = (F - 255.0 * a) / (1.0 - a)
    # patches come only from clean sky: not the band lit by the lip, not the rim
    src_ok = k & (yy + top > lip(xx + gl) + SRC_LIP_PAD) & ndi.binary_erosion(k, iterations=SRC_RIM)

    # the ring: [new sky GAP][F]; F stays where it is, the rest is quilted from F
    canvas = np.zeros((hh, P, 3))
    filled = np.zeros((hh, P), bool)
    smap = np.zeros((hh, P, 2), np.int64)
    canvas[:, GAP:] = F
    filled[:, GAP:] = k
    smap[:, GAP:, 0], smap[:, GAP:, 1] = yy, xx
    # the sources: the sky and its mirror image (a cloud's left edge, mirrored, ends a cloud on the
    # right; the picture has few right edges, the glass cuts the tower off there)
    src = np.concatenate([F, F[:, ::-1]], axis=1)
    canvas, smap = quilt(src, np.concatenate([src_ok, src_ok[:, ::-1]], axis=1), canvas, filled, smap)
    strip = poisson_ring(src, np.concatenate([k, k[:, ::-1]], axis=1), smap, filled, canvas)

    # Above the highest visible row the sky is never seen at rest (only when the camera drifts a
    # little): a plain gradient there, continuing the clear sky upwards.
    r0 = MARGIN_TOP - TOP_CALM                      # canvas row where the calm sky is fully in
    clear = k & (F[..., 2] - F[..., 0] > 150) & (yy + top < g["y_top"] - 40)
    cy = (yy + top)[clear].astype(float)
    slope = np.array([np.polyfit(cy, F[..., c][clear], 1)[0] for c in range(3)])
    ref = strip[r0:r0 + 16].mean(axis=0)
    ref = ndi.gaussian_filter1d(ref, 24, axis=0, mode="wrap")
    rows = np.arange(hh)[:, None, None]
    calm = ref[None] + slope[None, None, :] * (rows - r0 - 8)
    w = np.clip((r0 + TOP_CALM - rows) / TOP_CALM, 0, 1)
    w = w * w * (3 - 2 * w)
    strip = strip * (1 - w) + calm * w
    strip = even_clear_sky(strip, filled)
    print("sky: rows %d..%d, period %d (new sky %d px), highest visible row %d" % (top, bot, P, GAP, y_vis))
    return np.clip(strip, 0, 255), (gl - GAP, top, gl - GAP + P, bot), P


def poly_coverage(poly, H, W, ss=4):
    """Anti-aliased coverage (0..1) of a polygon, drawn only in its box."""
    xs, ys = zip(*poly)
    x0, y0 = max(int(min(xs)) - 2, 0), max(int(min(ys)) - 2, 0)
    x1, y1 = min(int(max(xs)) + 3, W), min(int(max(ys)) + 3, H)
    im = Image.new("L", ((x1 - x0) * ss, (y1 - y0) * ss), 0)
    ImageDraw.Draw(im).polygon([((x - x0) * ss, (y - y0) * ss) for x, y in poly], fill=255)
    out = np.zeros((H, W))
    out[y0:y1, x0:x1] = np.asarray(im.resize((x1 - x0, y1 - y0), Image.BOX), np.float64) / 255.0
    return out


def make_plane(H, W):
    """The paper plane: (alpha, the sky's hole under it, pivot, heading in degrees)."""
    alpha = np.clip(ndi.gaussian_filter(poly_coverage(PLANE, H, W), PLANE_SOFT), 0, 1)
    alpha[alpha < 0.004] = 0.0
    hole = ndi.binary_dilation(alpha > 0, iterations=PLANE_HOLE)
    # pivot: the outline's centroid (its centre of mass, the paper being even)
    x, y = np.array(PLANE).T
    cr = x * np.roll(y, -1) - np.roll(x, -1) * y
    area = cr.sum() / 2
    pivot = (float(((x + np.roll(x, -1)) * cr).sum() / (6 * area)), float(((y + np.roll(y, -1)) * cr).sum() / (6 * area)))
    heading = float(np.degrees(np.arctan2(PLANE_NOSE[1] - PLANE_TAIL[1], PLANE_NOSE[0] - PLANE_TAIL[0])))
    print("plane: %d px, pivot (%.1f, %.1f), heading %.1f deg" % ((alpha > 0.5).sum(), pivot[0], pivot[1], heading))
    return alpha, hole, pivot, heading


def paste_clean_sky(rgb, hole):
    """The art with the sky under the plane painted in (CLEAN_SKY, blended in over its feathered
    edge), and what is still not known of it. Without that file the hole is quilted like the new
    sky (smeared clouds: run clean_sky.py)."""
    path = os.path.join(PROJECT, CLEAN_SKY)
    if not os.path.exists(path):
        print("sky: no %s, the plane's hole is quilted (run tool/clean_sky.py)" % CLEAN_SKY)
        return rgb, hole
    clean = np.asarray(Image.open(path).convert("RGBA")).astype(np.float64)
    x0, y0 = CLEAN_SKY_AT
    h, w = clean.shape[:2]
    H, W = hole.shape
    if not (0 <= x0 and 0 <= y0 and x0 + w <= W and y0 + h <= H):
        raise SystemExit("%s does not fit the art: run tool/clean_sky.py" % CLEAN_SKY)
    box = (slice(y0, y0 + h), slice(x0, x0 + w))
    a = clean[..., 3:] / 255.0
    # where nothing was painted the crop keeps the art's own pixels: if they differ, the art (or
    # the plane's outline) changed since, and the crop would paint the wrong sky
    stale = np.abs(clean[..., :3] - rgb[box])[a[..., 0] == 0].max()
    if stale > 1:
        raise SystemExit("%s was made from another picture (diff %d): run tool/clean_sky.py" % (CLEAN_SKY, stale))
    out = rgb.copy()
    out[box] = rgb[box] * (1 - a) + clean[..., :3] * a
    painted = np.zeros(hole.shape, bool)
    painted[box] = a[..., 0] > 0.999
    left = hole & ~painted
    print("sky: the plane's hole painted in from %s (%d px left to quilt)" % (CLEAN_SKY, int(left.sum())))
    return out, left


def poly_mask(poly, H, W, ss=2):
    im = Image.new("L", (W * ss, H * ss), 0)
    ImageDraw.Draw(im).polygon([(x * ss, y * ss) for x, y in poly], fill=255)
    return np.asarray(im.resize((W, H), Image.BOX)) > 127


def trace_seats(rgb, H, W):
    """Each seat = its zone minus the wall that reaches into the zone from the wall side."""
    r, gch, b = [ndi.gaussian_filter(rgb[..., i], 1.0) for i in range(3)]
    blue = (b >= SEAT_MIN_B) & (b - r >= SEAT_MIN_BR)
    blue |= (r < SEAT_DARK[0]) & (b > SEAT_DARK[1]) & (b - gch > SEAT_DARK[2])
    green = (gch > r + 30) & (gch > b - 10)
    yellow = (r > 150) & (gch > 120) & (b < 150)
    yellow |= (r > b + 15) & (r > 60)                 # the strap's shaded (brown) end: no wall pixel is warm
    yellow |= (r > gch + 8) & (r > 60)                # its darkest, purplish tip: redder than green
    x0, y0, x1, y1 = BUCKLE_BOX
    sat = rgb.max(axis=2) - rgb.min(axis=2)
    buckle = np.zeros((H, W), bool)
    buckle[y0:y1, x0:x1] = (sat[y0:y1, x0:x1] < 120) & (rgb[y0:y1, x0:x1].mean(axis=2) > 90)
    fabric = blue | green | yellow | buckle
    fabric = ndi.binary_closing(fabric, iterations=2)

    border = np.zeros((H, W), bool)
    border[0, :] = border[-1, :] = border[:, 0] = border[:, -1] = True
    out = {}
    for name, zone_poly in (("seat_right", ZONE_RIGHT),):
        zone = poly_mask(zone_poly, H, W)
        wall_side = zone & ~ndi.binary_erosion(zone) & ~border
        lab, n = ndi.label(zone & ~fabric)
        touching = np.unique(lab[wall_side & (lab > 0)])
        wall = np.isin(lab, touching)
        m = zone & ~wall
        if name == "seat_right":
            # beside the rim the limit decides (the wall there is as blue as the fabric); further
            # left, colour does (the cushion's top rises over the last rim rows)
            lim = seat_right_limit(rgb, green | yellow, zone, H)
            xs = np.arange(W)[None, :]
            near = (lim >= 0)[:, None] & (xs >= lim[:, None] - SEAT_EDGE_BAND)
            m = np.where(near, zone & (xs >= lim[:, None]), m)
        pad = 6                                           # the image border is not an edge
        m = np.pad(m, pad, mode="edge")
        m = ndi.binary_opening(m, structure=disk(4))[pad:-pad, pad:-pad]   # no specks or spurs
        for _ in range(8):                                # but the strap's thin tip is no spur: warm
            m |= ndi.binary_dilation(m) & yellow & zone   # pixels are never wall
        lab, n = ndi.label(m)
        if n > 1:
            sizes = ndi.sum(m, lab, range(1, n + 1))
            m = lab == (1 + int(np.argmax(sizes)))
        m = ndi.binary_fill_holes(m)
        # a soft edge a little outside the traced one: the lit rim of the fabric goes with the seat
        sd = np.where(m, -ndi.distance_transform_edt(m), ndi.distance_transform_edt(~m))
        out[name] = np.clip(0.5 - (sd - SEAT_RIM) / 1.2, 0, 1)
    return out


def calm_wrap(strip, box):
    """Turn the ring so its ends meet at its calmest column (the same picture, the box moves with
    it). Lossy WebP codes the picture's left and right edges apart: at a busy column that step
    would be a line crossing the window once a period; at a calm one it is as small as any other."""
    f = strip.astype(np.float64)
    gx = np.abs(np.roll(f, -1, axis=1) - f).mean(axis=2)
    gy = np.abs(np.diff(f, axis=0, append=f[-1:])).mean(axis=2)
    r = int(np.argmin(ndi.uniform_filter1d((gx + gy).sum(axis=0), 17, mode="wrap")))
    print("sky: the strip's ends meet at its column %d" % r)
    return np.roll(strip, -r, axis=1), (box[0] + r, box[1], box[2] + r, box[3])


def seat_right_limit(rgb, green, zone, H):
    """Per row, the x where our seat starts (-1: no limit, colour decides)."""
    lim = np.full(H, -1.0)
    red = ndi.gaussian_filter(rgb[..., 0], 0.7)
    ex, ey = zip(*SEAT_EDGE)
    ys = np.arange(ey[0], ey[-1] + 1)
    peaks = []
    for y, x in zip(ys, np.interp(ys, ey, ex)):
        x0 = int(round(x)) - 6
        peaks.append(x0 + int(np.argmax(red[y, x0:x0 + 13])))
    peaks = ndi.gaussian_filter1d(ndi.median_filter(np.array(peaks, float), 9, mode="nearest"), 1.5, mode="nearest")
    # the seat starts at the dark outline 2-3 px in front of the rim (the darkest of the 4 px)
    outline = [p - 4 + int(np.argmin(rgb[y, p - 4:p, 0])) for y, p in zip(ys, np.round(peaks).astype(int))]
    outline = ndi.gaussian_filter1d(ndi.median_filter(np.array(outline, float), 5, mode="nearest"), 1.0, mode="nearest")
    lim[ys] = outline - 0.5
    # the back's top above the headrest: the first bright line from the left, a smooth curve
    lum = ndi.gaussian_filter(rgb.mean(axis=2), 0.7)
    by, bx = [], []
    for y in range(*BACK_TOP_ROWS):
        xs = np.nonzero(zone[y, BACK_TOP_X:])[0] + BACK_TOP_X
        if xs.size < 8:
            continue
        row = lum[y, xs[0]:xs[-1] + 1]
        hits = np.nonzero((row[1:-1] > 195) & (row[1:-1] >= row[:-2]) & (row[1:-1] >= row[2:]))[0]
        if hits.size:
            by.append(y)
            bx.append(xs[0] + 1 + hits[0])
    by, bx = np.array(by, float), np.array(bx, float)
    keep = np.ones(len(by), bool)
    for _ in range(3):
        c = np.polyfit(by[keep], bx[keep], 2)
        keep = np.abs(np.polyval(c, by) - bx) < 2.5
    rows = np.arange(int(by[keep].min()), int(by[keep].max()) + 1)
    back = np.full(H, -1.0)
    back[rows] = np.polyval(c, rows) - 0.5
    print("seat back top: rim over rows %d-%d, rms %.2f px" % (rows[0], rows[-1], np.sqrt(np.mean((np.polyval(c, by[keep]) - bx[keep]) ** 2))))
    first = np.full(H, -1.0)
    for y in range(*HEADREST_ROWS):
        g = np.nonzero(green[y] & zone[y])[0]
        if g.size:
            first[y] = g.min() - 1.0
    hr = np.arange(*HEADREST_ROWS)
    ok = first[hr] >= 0
    first[hr[ok]] = ndi.median_filter(first[hr[ok]], 5, mode="nearest")
    lim[hr] = np.where(ok, first[hr], lim[hr])
    # where the back's tip meets the headrest, a row holds both: the seat starts at the first
    both = (back >= 0) & (lim >= 0)
    lim = np.where(both, np.minimum(lim, back), np.where(back >= 0, back, lim))
    print("seat edge: rim traced over rows %d-%d, peak drift from the guide max %.1f px"
          % (ys[0], ys[-1], np.abs(peaks - np.interp(ys, ey, ex)).max()))
    return lim


def disk(r):
    y, x = np.mgrid[-r:r + 1, -r:r + 1]
    return x * x + y * y <= r * r


def build(src, out_dir, prev_dir):
    img = Image.open(src).convert("RGB")
    scale = WORK_W / img.width
    img = img.resize((WORK_W, round(img.height * scale)), Image.LANCZOS)
    W, H = img.size
    rgb = np.asarray(img).astype(np.float64)
    g = GLASS

    inside, cut, _ = glass_masks(g, H, W)
    shade, lip = make_shade(rgb, g, inside, H, W)
    plane, hole, pivot, heading = make_plane(H, W)
    sky_rgb, hole = paste_clean_sky(rgb, hole)
    strip, sky_box, period = make_sky(sky_rgb, g, inside, shade * (inside > 0), lip, hole, H, W)
    strip, sky_box = calm_wrap(strip, sky_box)
    if os.environ.get("SKY_DUMP"):
        np.save(os.environ["SKY_DUMP"], strip)
    shade = shade * (cut > 0)     # the cut is GLASS_GROW wider than the glass: the shade fills it too
    seats = trace_seats(rgb, H, W)

    # cabin: wall, frame and shade; the open glass cut out; under the seats the wall is filled in
    under = np.zeros((H, W), bool)
    for a in seats.values():
        under |= a > 0.01
    under = ndi.binary_dilation(under, iterations=WALL_HALO)
    solid = 1.0 - cut * (1.0 - shade)                 # the shade is part of the cabin
    cab_rgb = fill_unknown(rgb, ~under & (solid > 0.999))
    # inside the glass: the white veil of the edge glow (static, the sky moves under it), and at the
    # very edge the glass's own hazy rim, as the picture has it (the quilted sky there would be
    # sharp clouds right up to the frame)
    yy, xx = np.mgrid[0:H, 0:W]
    open_glass = cut * (1.0 - shade)
    veil = glow_alpha(g, xx + 0.5, yy + 0.5, lip) * open_glass
    d_in = -glass_dist(g, xx + 0.5, yy + 0.5)
    ramp = np.clip((RIM_W - d_in) / RIM_W, 0, 1)
    ramp = ramp * ramp * (3 - 2 * ramp)               # eased on its own: the glass edge's coverage stays linear,
    rim = ramp * open_glass                           # or the frame goes see-through (open_glass already
                                                      # stops at the shade: no gap at the lip's ends)
    over = rim + (1 - rim) * veil                     # what covers the sky, of the open glass
    cab_alpha = solid + over
    # the frame round the glass must be solid: a see-through pixel there shows the clouds drift by
    d_out = glass_dist(g, xx + 0.5, yy + 0.5)
    band = (d_out > GLASS_GROW + 0.5) & (d_out <= GLASS_GROW + 3) & (yy > lip(xx) + LIP_BELOW)
    holes = int((cab_alpha[band] < 0.999).sum())
    print("cabin: %d see-through px in the frame band round the glass" % holes)
    if holes:
        raise SystemExit("the window frame is see-through in %d px: check the rim and the cut" % holes)
    c_over = (rim[..., None] * rgb + ((1 - rim) * veil)[..., None] * 255.0) / np.maximum(over, 1e-6)[..., None]
    mix = np.where(cab_alpha > 0, solid / np.maximum(cab_alpha, 1e-6), 1.0)[..., None]
    cab_rgb = cab_rgb * mix + c_over * (1 - mix)
    # the open part of the glass: everything below the lowest point of the shade's lip
    lip_xs = np.linspace(g["cx"] - g["A"], g["cx"] + g["A"], 257)
    open_top = float(np.ceil(lip(lip_xs).max() + LIP_BELOW + 1.0))

    layers = [
        ("sky.webp", "sky", strip, np.ones(strip.shape[:2]), sky_box),
        ("plane.webp", "plane", decontaminate(rgb, plane), plane, None),
        ("cabin.webp", "cabin", cab_rgb, cab_alpha, None),
        ("seat_right.webp", "seat", decontaminate(rgb, seats["seat_right"]), seats["seat_right"], None),
    ]

    os.makedirs(out_dir, exist_ok=True)
    for old in os.listdir(out_dir):
        if old.endswith((".png", ".webp")):
            os.remove(os.path.join(out_dir, old))
    doc = {
        "size": [W, H],
        "glass": {
            "left": g["cx"] - g["A"], "top": g["y_top"] - g["B"],
            "right": g["cx"] + g["A"], "bottom": g["y_bot"] + g["B"],
            "cx": g["cx"], "a": g["A"], "b": g["B"], "yTop": g["y_top"], "yBottom": g["y_bot"], "n": g["N"],
            "openTop": open_top,
            "note": "straight sides between yTop and yBottom, superellipse ends |dx/a|^n + |dy/b|^n = 1; "
                    "the shade covers the glass above its lip, rows below openTop are open everywhere",
        },
        "layers": [],
    }
    saved = []
    for name, role, lrgb, la, box in layers:
        if box is None:
            bx = alpha_bbox(la)
            arr = to_rgba(lrgb, la)[bx[1]:bx[3], bx[0]:bx[2]]
        else:
            bx = list(box)
            arr = to_rgba(lrgb, la)
        im = Image.fromarray(arr)
        path = os.path.join(out_dir, name)
        if role == "sky":
            im.convert("RGB").save(path, "WEBP", **WEBP)
        else:
            im.save(path, "WEBP", **WEBP)
        entry = {"file": name, "role": role, "bbox": [round(v, 2) for v in bx]}
        if role == "sky":
            entry["period"] = period
        if role == "plane":
            entry["pivot"] = [round(v, 2) for v in pivot]
            entry["heading"] = round(heading, 2)
        doc["layers"].append(entry)
        saved.append((name, role, bx, path))
    with open(os.path.join(out_dir, "layers.json"), "w") as fh:
        json.dump(doc, fh, indent=2)
        fh.write("\n")
    print(json.dumps(doc, indent=2))
    for name, *_ , path in saved:
        print("%-16s %7.1f KB" % (name, os.path.getsize(path) / 1024))
    previews(rgb, saved, doc, prev_dir)


def previews(rgb, saved, doc, prev_dir):
    os.makedirs(prev_dir, exist_ok=True)
    H, W = rgb.shape[:2]

    def compose(shift=None):
        base = Image.new("RGBA", (W, H), (255, 0, 255, 255))
        for name, role, bx, path in saved:
            im = Image.open(path).convert("RGBA")
            dx, dy = (shift or {}).get(role, (0, 0))
            layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
            for k in ((-2, -1, 0, 1, 2) if role == "sky" else (0,)):   # the sky repeats sideways
                layer.paste(im, (int(bx[0]) + dx + k * im.width, int(bx[1]) + dy))
            base.alpha_composite(layer)
        return base

    comp = compose()
    comp.convert("RGB").save(os.path.join(prev_dir, "composite.png"))
    diff = np.abs(np.asarray(comp.convert("RGB")).astype(float) - rgb).mean(axis=2)
    print("unshifted mean abs diff: %.3f / 255, p99 %.1f, max %.0f" % (diff.mean(), np.percentile(diff, 99), diff.max()))
    Image.fromarray(np.clip(diff * 8, 0, 255).astype(np.uint8)).save(os.path.join(prev_dir, "diff_x8.png"))
    for i, sx in enumerate((150, 300, 450, 600)):
        compose({"sky": (sx, 0), "seat": (-14, 6)}).convert("RGB").crop((300, 850, 1440, 2000)).resize((570, 575)).save(
            os.path.join(prev_dir, "shifted_%d.png" % i))
    sky = next(p for n, r, b, p in saved if r == "sky")
    im = Image.open(sky).convert("RGB")
    twice = Image.new("RGB", (im.width * 2, im.height))
    twice.paste(im, (0, 0))
    twice.paste(im, (im.width, 0))
    twice.resize((im.width, im.height // 2), Image.LANCZOS).save(os.path.join(prev_dir, "sky_twice.png"))
    for name, role, bx, path in saved:
        im = Image.open(path).convert("RGBA")
        cb = Image.new("RGBA", im.size, (255, 0, 255, 255))
        cb.alpha_composite(im)
        cb.convert("RGB").save(os.path.join(prev_dir, "layer_" + name.replace(".webp", ".png")))


def main(argv):
    prev = DEFAULT_PREVIEW
    if "--preview" in argv:
        i = argv.index("--preview")
        prev = argv[i + 1]
        argv = argv[:i] + argv[i + 2:]
    args = [a for a in argv if not a.startswith("--")]
    src = args[0] if len(args) > 0 else DEFAULT_SRC
    out = args[1] if len(args) > 1 else DEFAULT_OUT
    build(src, out, prev)


if __name__ == "__main__":
    main(sys.argv[1:])
