"""The original scenery behind the interface: a dusk sky, hills and pines; and text with a soft shadow."""
import math

import numpy as np
from PIL import Image, ImageDraw, ImageFilter


def ridge(width, seed, rough):
    """Heights of a mountain line between 0 and 1: a few octaves of smooth noise."""
    rng, x, out = np.random.default_rng(seed), np.linspace(0, 1, width), np.zeros(width)
    for octave in range(1, 8):
        n = 2**octave + 2
        out += np.interp(x * (n - 1), np.arange(n), rng.random(n)) * rough**octave
    out -= out.min()
    return out / out.max()


def scenery(size, moon, seed=7):
    w, h = size
    yy, xx = np.mgrid[0:h, 0:w].astype("float32")
    stops = [0, 0.35, 0.62, 0.8, 1]
    sky = np.stack([np.interp(yy / h, stops, c) for c in ((15, 34, 92, 168, 120), (18, 32, 58, 96, 62), (36, 50, 58, 60, 44))], -1)
    mx, my, mr = moon[0] * w, moon[1] * h, moon[2] * h
    dist = np.hypot(xx - mx, yy - my)
    glow = np.exp(-dist / (mr * 2.6))[..., None] * np.array([190, 120, 46])
    sky += glow
    disc = np.clip((mr - dist) / 2 + 0.5, 0, 1)[..., None]
    face = np.array([255, 226, 150]) - (dist / mr)[..., None] * np.array([18, 40, 60])
    sky = sky * (1 - disc) + face * disc
    img = Image.fromarray(np.clip(sky, 0, 255).astype("uint8"), "RGB")
    d = ImageDraw.Draw(img, "RGBA")
    rng = np.random.default_rng(seed)
    for _ in range(int(w * h / 14000)):
        x, y = rng.random() * w, rng.random() ** 1.6 * h * 0.5
        if math.hypot(x - mx, y - my) > mr * 1.6:
            r = rng.random() * h * 0.0011 + h * 0.0005
            d.ellipse((x - r, y - r, x + r, y + r), fill=(255, 240, 215, int(60 + 150 * rng.random())))
    layers = [(0.60, 0.26, (96, 62, 62)), (0.70, 0.22, (62, 42, 50)), (0.80, 0.18, (36, 27, 36)), (0.90, 0.12, (17, 14, 20))]
    for i, (base, tall, color) in enumerate(layers):
        line = (base - ridge(w, seed * 31 + i, 0.52) * tall + tall * 0.35) * h
        if i >= 2:
            # Pines on the near hills.
            step = max(3, int(h * (0.012 if i == 2 else 0.02)))
            for x in range(0, w, step):
                size_ = h * (0.035 if i == 2 else 0.07) * (0.5 + rng.random())
                for lx in range(max(0, int(x - size_ * 0.2)), min(w, int(x + size_ * 0.2))):
                    line[lx] = min(line[lx], line[x] - size_ * (1 - abs(lx - x) / (size_ * 0.2)) * 0.9)
        d.polygon([(0, h), *((x, float(line[x])) for x in range(0, w, 2)), (w, h)], fill=color + (255,))
        haze = Image.new("RGBA", (w, h), (0, 0, 0, 0))
        ImageDraw.Draw(haze).rectangle((0, int((base + 0.02) * h), w, h), fill=(190, 110, 60, 26 if i < 3 else 0))
        img.paste(haze.convert("RGB"), (0, 0), haze.getchannel("A").filter(ImageFilter.GaussianBlur(h * 0.03)))
        d = ImageDraw.Draw(img, "RGBA")
    return img


def shade(img, side, reach, strength):
    """Darkens one side of a picture so that text on it can be read."""
    w, h = img.size
    ramp = np.linspace(1, 0, h if side == "top" else w)
    ramp = np.clip((ramp - (1 - reach)) / reach, 0, 1) ** 1.2 * 255 * strength
    a = np.repeat(ramp[:, None], w, 1) if side == "top" else np.repeat(ramp[None, :], h, 0)
    img.paste(Image.new("RGB", (w, h), (10, 7, 8)), (0, 0), Image.fromarray(a.astype("uint8"), "L"))


def write(img, xy, text, font, color, anchor="la", blur=6):
    shadow = Image.new("L", img.size, 0)
    ImageDraw.Draw(shadow).text((xy[0], xy[1] + 3), text, font=font, fill=230, anchor=anchor)
    img.paste(Image.new("RGB", img.size, (0, 0, 0)), (0, 0), shadow.filter(ImageFilter.GaussianBlur(blur)))
    ImageDraw.Draw(img).text(xy, text, font=font, fill=color, anchor=anchor)
