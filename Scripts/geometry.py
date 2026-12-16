"""Scoring only. A predicted box and a target use the same unit square."""

from math import isfinite


def overlap(actual, target):
    if not all(isinstance(actual.get(k), (int, float)) and isfinite(actual[k]) for k in "xywh"):
        return 0
    x, y, w, h = (actual[k] for k in "xywh")
    if min(x, y) < 0 or min(w, h) <= 0 or max(x + w, y + h) > 1000:
        return 0
    u, v, a, b = (target[k] for k in "xywh")
    dw = max(0, min(x + w, u + a) - max(x, u))
    dh = max(0, min(y + h, v + b) - max(y, v))
    return round(dw * dh / (w * h + a * b - dw * dh), 5)
