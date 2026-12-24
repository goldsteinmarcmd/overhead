#!/usr/bin/env python3
"""Draws the 1024 px app icon from the app's own Earth texture. Needs numpy and Pillow."""
from pathlib import Path
import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
N, SS = 1024, 2
S = N * SS
day = np.asarray(Image.open(ROOT / "Overhead/Resources/earth-day.jpg").convert("RGB"), dtype=np.float32) / 255
night = np.asarray(Image.open(ROOT / "Overhead/Resources/earth-night.jpg").convert("RGB"), dtype=np.float32) / 255

yy, xx = np.mgrid[0:S, 0:S].astype(np.float32) / S
cx, cy, r = 0.50, 0.99, 0.60                       # Earth rises from the bottom edge
x, y = (xx - cx) / r, (cy - yy) / r
d = np.hypot(x, y)
z = np.sqrt(np.clip(1 - d * d, 0, 1))
lat0, lon0 = np.radians(8), np.radians(-70)        # the Americas, tilted to show their coasts
lat = np.arcsin(np.clip(y * np.cos(lat0) + z * np.sin(lat0), -1, 1))
lon = lon0 + np.arctan2(x, z * np.cos(lat0) - y * np.sin(lat0))


def sample(tex):
    h, w = tex.shape[:2]
    u = ((lon / (2 * np.pi) + 0.5) % 1 * (w - 1)).astype(int)
    v = np.clip((0.5 - lat / np.pi) * (h - 1), 0, h - 1).astype(int)
    return tex[v, u] ** 2.2


light = np.clip(x * -0.62 + y * 0.62 + z * 0.48, -1, 1)
lit = np.clip((light + 0.05) / 0.4, 0, 1)[..., None]
earth = sample(day) * (0.03 + 1.5 * lit) + sample(night) * (1 - lit) * [1.0, 0.8, 0.5]
rim = ((1 - z) ** 3)[..., None]
earth += np.array([0.10, 0.42, 0.75]) * rim * (0.15 + 1.1 * lit)

sky = np.array([0.0020, 0.0036, 0.0085]) + np.array([0.004, 0.012, 0.030]) * yy[..., None]
glow = np.exp(-np.clip(d - 1, 0, None) * 16)[..., None]
sky = sky + np.array([0.09, 0.42, 0.78]) * glow * (0.35 + 0.6 * np.clip(-x * 0.5 + 0.5, 0, 1))[..., None]
edge = np.clip((1 - d) * r * S + 0.5, 0, 1)[..., None]
img = sky * (1 - edge) + earth * edge


def over(mask, color):
    global img
    img = img * (1 - mask[..., None]) + np.array(color) * mask[..., None]


# One orbit, passing overhead, with one satellite on it.
ox, oy, a, b, tilt = 0.5, 0.93, 0.70, 0.60, np.radians(-20)
px, py = xx - ox, yy - oy
qx, qy = px * np.cos(tilt) + py * np.sin(tilt), -px * np.sin(tilt) + py * np.cos(tilt)
f = np.hypot(qx / a, qy / b)
grad = np.hypot(qx / a**2, qy / b**2) / np.maximum(f, 1e-6)
over(np.clip(0.0052 * S - np.abs(f - 1) / np.maximum(grad, 1e-6) * S + 0.5, 0, 1) * 0.9, [0.80, 0.90, 1.0])
t = np.radians(-68)
ex, ey = a * np.cos(t), b * np.sin(t)
sx, sy = ox + ex * np.cos(tilt) - ey * np.sin(tilt), oy + ex * np.sin(tilt) + ey * np.cos(tilt)
sd = np.hypot(xx - sx, yy - sy)
img += (np.exp(-(sd / 0.075) ** 2) * 0.55)[..., None] * np.array([1.0, 0.47, 0.01])
over(np.clip((0.046 - sd) * S + 0.5, 0, 1), [1.0, 0.474, 0.001])

out = (np.clip(img, 0, 1) ** (1 / 2.2) * 255 + 0.5).astype(np.uint8)
Image.fromarray(out).resize((N, N), Image.LANCZOS).save(
    ROOT / "Overhead/Resources/Assets.xcassets/AppIcon.appiconset/icon.png")
