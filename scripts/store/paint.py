"""Paints the drawing list of layout.lua: text with the game's font, textures from a local export of its art.

The art belongs to Blizzard and is not part of this repository: build/gameart (git-ignored) holds FRIZQT__.TTF and the
icons as PNG files, named like the icon in lower case.
"""
import functools
import pathlib
import re

from PIL import Image, ImageChops, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parents[2]
ART = ROOT / "build/gameart"
SCALE = 2
MISSING = set()

ESCAPE = re.compile(
    r"\|T(?P<tex>[^|]*)\|t|\|A[^|]*\|a|\|cn[^:|]*:|\|c(?P<color>[0-9a-fA-F]{8})|(?P<reset>\|r)|\|H.*?\|h|\|h|\|K(?P<k>.*?)\|k|(?P<pipe>\|\|)", re.S
)


@functools.lru_cache(None)
def font(name, size, scale=1):
    return ImageFont.truetype(str(ART / "FRIZQT__.TTF"), round(size * scale))


@functools.lru_cache(200000)
def width(text: str, name: str, size: float) -> float:
    return font(name, size, 8).getlength(text) / 8


def pieces(text: str):
    """Yields (kind, value, color): kind is "text" or "tex"."""
    pos, color = 0, None
    for m in ESCAPE.finditer(text):
        if m.start() > pos:
            yield "text", text[pos : m.start()], color
        pos = m.end()
        if m.group("tex") is not None:
            parts = m.group("tex").split(":")
            h = float(parts[1])
            yield "tex", (parts[0], float(parts[2]) if len(parts) > 2 else h, h), color
        elif m.group("color"):
            c = m.group("color")
            color = tuple(int(c[i : i + 2], 16) for i in (2, 4, 6))
        elif m.group("reset"):
            color = None
        elif m.group("k") is not None:
            yield "text", "BNet", color
        elif m.group("pipe"):
            yield "text", "|", color
    if pos < len(text):
        yield "text", text[pos:], color


@functools.lru_cache(20000)
def flow(text: str, name: str, size: float, limit: float):
    """Breaks text into lines of (kind, value, color, width)."""
    words = []
    for kind, value, color in pieces(text):
        if kind == "tex":
            tex, tw, th = value
            tw, th = tw or size, th or size  # 0 in an inline texture means the height of the font
            words.append((kind, (tex, tw, th), color, tw))
            continue
        for part in re.findall(r"\n|[^\S\n]+|\S+", value):
            words.append(("text", part, color, 0 if part == "\n" else width(part, name, size)))
    lines, line, used = [], [], 0.0
    for word in words:
        kind, value, color, w = word
        if value == "\n":
            lines.append(line)
            line, used = [], 0.0
            continue
        space = kind == "text" and value.isspace()
        if used + w > limit + 0.01 and line and not space:
            while line and line[-1][0] == "text" and line[-1][1].isspace():
                line.pop()
            lines.append(line)
            line, used = [], 0.0
        if w > limit and kind == "text":
            chunk = ""
            for ch in value:
                if width(chunk + ch, name, size) > limit and chunk:
                    lines.append([("text", chunk, color, width(chunk, name, size))])
                    chunk = ""
                chunk += ch
            value, w = chunk, width(chunk, name, size)
        line.append((kind, value, color, w))
        used += w
    lines.append(line)
    return lines


def text(base, i, clip):
    size, k = i.size * i.scale, SCALE
    limit = (i.r - i.l) / i.scale
    lines = flow(i.text, i.font, i.size, limit + 0.6 if i.wrap else 1e9)
    f = font(i.font, size, k)
    step = (round(i.size * 1.21) + i.spacing) * i.scale
    height = step * len(lines) - i.spacing * i.scale
    top = i.t if i.top else (i.t + i.b) / 2 + height / 2
    color = rgba(i.r1, i.g1, i.b1, i.a)
    layer = Image.new("RGBA", (clip[2] - clip[0], clip[3] - clip[1]), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    H = base.size[1]
    for n, line in enumerate(lines):
        total = sum(w for *_, w in line)
        if not i.wrap and total > limit + 1:
            line = ellipsis(line, limit, i.font, i.size)
            total = sum(w for *_, w in line)
        x = i.l if i.justify == "LEFT" else i.r - total * i.scale if i.justify == "RIGHT" else (i.l + i.r - total * i.scale) / 2
        y = H - (top - n * step) * k
        for kind, value, own, w in line:
            px = round(x * k) - clip[0]
            if kind == "tex":
                file, tw, th = value
                if image(file) is not None:
                    tex = image(file).resize((round(tw * k * i.scale), round(th * k * i.scale)), Image.LANCZOS)
                    spare = Image.new("RGBA", layer.size, (0, 0, 0, 0))
                    spare.paste(tex, (px, round(y - clip[1] + (step * k - tex.height) / 2)))
                    layer.alpha_composite(spare)
            else:
                if i.shadow:
                    d.text((px + k, round(y - clip[1] + step * k / 2) + k), value, font=f, fill=(0, 0, 0, color[3]), anchor="lm")
                d.text((px, round(y - clip[1] + step * k / 2)), value, font=f, fill=(own or color[:3]) + (color[3],), anchor="lm")
            x += w * i.scale
    base.paste(layer.convert("RGB"), clip[:2], layer.getchannel("A"))


def ellipsis(line, limit, name, size):
    out, used, dots = [], 0.0, width("...", name, size)
    for kind, value, color, w in line:
        if used + w + dots <= limit:
            out.append((kind, value, color, w))
            used += w
            continue
        if kind == "text":
            while value and used + width(value, name, size) + dots > limit:
                value = value[:-1]
            out.append((kind, value + "...", color, width(value + "...", name, size)))
        break
    return out


@functools.lru_cache(None)
def image(name):
    """A texture of the game by its path or file name; None (and noted) when the export lacks it."""
    key = str(name).replace("\\", "/").rstrip("/").split("/")[-1].lower().removesuffix(".blp")
    path = ART / "icons" / f"{key}.png"
    if not path.is_file():
        MISSING.add(str(name))
        return None
    return Image.open(path).convert("RGBA")


def rgba(r, g, b, a):
    return tuple(max(0, min(255, round(v * 255))) for v in (r, g, b, a))


def blend(base, layer, x, y, clip):
    l, t, r, b = max(x, clip[0]), max(y, clip[1]), min(x + layer.width, clip[2]), min(y + layer.height, clip[3])
    if r <= l or b <= t:
        return
    part = layer.crop((l - x, t - y, r - x, b - y))
    base.paste(part.convert("RGB"), (l, t), part.getchannel("A"))


def texture(i, bw, bh):
    color = (i.r1, i.g1, i.b1, i.a)
    if i.file is None:
        return Image.new("RGBA", (bw, bh), rgba(*color))
    name = str(i.file).lower()
    if "statusbar" in name:
        # The bar art of the game: the color, lighter on top.
        ramp = Image.linear_gradient("L").resize((bw, bh))
        light = Image.new("RGB", (bw, bh), rgba(*(min(1, v * 1.15) for v in color[:3]), 1)[:3])
        dark = Image.new("RGB", (bw, bh), rgba(*(v * 0.7 for v in color[:3]), 1)[:3])
        out = Image.composite(dark, light, ramp)
        out.putalpha(round(color[3] * 255))
        return out
    src = image(i.file)
    if src is None:
        return None
    if i.coords:
        left, right, top, bottom = (i.coords[k] for k in (1, 2, 3, 4))
        src = src.crop((round(left * src.width), round(top * src.height), round(right * src.width), round(bottom * src.height)))
    src = src.resize((bw, bh), Image.LANCZOS)
    tint = rgba(*color)
    out = ImageChops.multiply(src.convert("RGB"), Image.new("RGB", (bw, bh), tint[:3]))
    out.putalpha(src.getchannel("A").point(lambda v: v * tint[3] // 255))
    return out


def paint(base, i):
    W, H = base.size
    c = i.clip
    clip = (max(0, round(c[1] * SCALE)), max(0, round(H - c[4] * SCALE)), min(W, round(c[3] * SCALE)), min(H, round(H - c[2] * SCALE)))
    if clip[2] <= clip[0] or clip[3] <= clip[1] or i.a <= 0:
        return
    if i.kind == "line":
        layer = Image.new("RGBA", base.size, (0, 0, 0, 0))
        d = ImageDraw.Draw(layer)
        a, b = (i.l * SCALE, H - i.b * SCALE), (i.r * SCALE, H - i.t * SCALE)
        w = max(1, round(i.width * SCALE))
        color = rgba(i.r1, i.g1, i.b1, i.a)
        d.line((a, b), fill=color, width=w)
        for x, y in (a, b):
            d.ellipse((x - w / 2, y - w / 2, x + w / 2, y + w / 2), fill=color)
        blend(base, layer, 0, 0, clip)
        return
    if i.kind == "text":
        text(base, i, clip)
        return
    box = [round(i.l * SCALE), round(H - i.t * SCALE), round(i.r * SCALE), round(H - i.b * SCALE)]
    bw, bh = box[2] - box[0], box[3] - box[1]
    if bw <= 0 or bh <= 0 or box[2] <= clip[0] or box[0] >= clip[2] or box[3] <= clip[1] or box[1] >= clip[3]:
        return
    if i.kind == "panel":
        layer = Image.new("RGBA", (bw, bh), (0, 0, 0, 0))
        bg = [i.bg[k] for k in (1, 2, 3, 4)]
        edge = [i.edge[k] for k in (1, 2, 3, 4)]
        ImageDraw.Draw(layer).rounded_rectangle(
            (0, 0, bw - 1, bh - 1), radius=5 * SCALE, fill=rgba(*bg[:3], bg[3] * i.a),
            outline=rgba(*(v * 0.75 for v in edge[:3]), edge[3] * i.a), width=SCALE)
    else:
        layer = texture(i, bw, bh)
    if layer is not None:
        blend(base, layer, box[0], box[1], clip)
