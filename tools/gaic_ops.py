"""RoIAlign und RoDAlign aus GAIC (Zeng et al.), als NumPy-Nachbau der CPU-Fassung.
Die Swift-Fassung in LarpCam/GAIC.swift rechnet genau dasselbe."""
import numpy as np


def _bilinear(feat, h, w):
    # feat: C x H x W, h/w: Felder gleicher Form
    C, H, W = feat.shape
    hs = np.minimum(np.floor(h), H - 2).astype(np.int64)
    ws = np.minimum(np.floor(w), W - 2).astype(np.int64)
    hr = (h - hs)[None]
    wr = (w - ws)[None]
    ul = feat[:, hs, ws]
    ur = feat[:, hs, ws + 1]
    dl = feat[:, hs + 1, ws]
    dr = feat[:, hs + 1, ws + 1]
    return ul * (1 - hr) * (1 - wr) + ur * (1 - hr) * wr + dl * hr * (1 - wr) + dr * hr * wr


def roi_align(feat, box, size, scale):
    """feat C x H x W, box x1 y1 x2 y2 in Eingabepixeln, Ausgabe C x size x size"""
    C, H, W = feat.shape
    x1, y1, x2, y2 = [np.float32(v) * np.float32(scale) for v in box]
    rw = max(x2 - x1 + 1.0, 0.0)
    rh = max(y2 - y1 + 1.0, 0.0)
    bh = np.float32(rh / (size - 1.0))
    bw = np.float32(rw / (size - 1.0))
    ph, pw = np.meshgrid(np.arange(size, dtype=np.float32), np.arange(size, dtype=np.float32), indexing="ij")
    h = ph * bh + y1
    w = pw * bw + x1
    out = _bilinear(feat, h, w)
    out[:, (h < 0) | (h >= H) | (w < 0) | (w >= W)] = 0
    return out.astype(np.float32)


def rod_align(feat, box, size, scale):
    C, H, W = feat.shape
    x1, y1, x2, y2 = [np.float32(v) * np.float32(scale) for v in box]
    bh = np.float32((H - 1.001) / (size - 1.0))
    bw = np.float32((W - 1.001) / (size - 1.0))
    ph, pw = np.meshgrid(np.arange(size, dtype=np.float32), np.arange(size, dtype=np.float32), indexing="ij")
    h = ph * bh
    w = pw * bw
    out = _bilinear(feat, h, w)
    out[:, (h >= y1) & (h <= y2) & (w >= x1) & (w <= x2)] = 0
    return out.astype(np.float32)


def avg2(x):
    return 0.25 * (x[:, :-1, :-1] + x[:, 1:, :-1] + x[:, :-1, 1:] + x[:, 1:, 1:])


def features(feat, box, align=9, scale=1 / 16):
    """Eingang für den Bewertungskopf: 2·C x align x align"""
    a = avg2(roi_align(feat, box, align + 1, scale))
    b = avg2(rod_align(feat, box, align + 1, scale))
    return np.concatenate([a, b], 0)
