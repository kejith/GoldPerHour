#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0", "pillow", "numpy"]
# ///
"""Paints the banner and the pictures for the project page into docs/store.

    uv run scripts/store_images.py            renew the pictures that look different now
    uv run scripts/store_images.py --check    only say which ones would change

The interface is the addon's own code running in a simulated client (scripts/store), with three made-up characters and
made-up prices. Icons and the font of the game come from a local export in build/gameart: see docs/curseforge.md.
Scenery and banner are original.
"""
import argparse
import io
import pathlib
import sys
import urllib.request

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts/store"))
import paint  # noqa: E402
import scene  # noqa: E402
from client import Client  # noqa: E402
from scenery import scenery, shade, write  # noqa: E402

STORE = ROOT / "docs/store"
FULL = (1366 * paint.SCALE, 768 * paint.SCALE)
SIZE = (1600, 900)
BANNER = (1600, 400)
GOLD, PALE = (255, 214, 92), (232, 220, 200)
TITLE_FONT = "https://raw.githubusercontent.com/google/fonts/main/ofl/cinzel/Cinzel%5Bwght%5D.ttf"


def title_font(size):
    """Cinzel, under the SIL Open Font License. Only used for these pictures, not part of the addon."""
    path = ROOT / "build/Cinzel.ttf"
    if not path.is_file():
        path.parent.mkdir(exist_ok=True)
        with urllib.request.urlopen(TITLE_FONT, timeout=60) as r:
            path.write_bytes(r.read())
    font = ImageFont.truetype(str(path), size)
    font.set_variation_by_axes([700])
    return font


def text_font(size):
    return ImageFont.truetype(str(paint.ART / "FRIZQT__.TTF"), size)


def banner():
    k = 2
    img = scenery((BANNER[0] * k, BANNER[1] * k), (0.84, 0.4, 0.27), seed=5)
    shade(img, "left", 0.75, 0.75)
    logo = Image.open(ROOT / "logo.png").convert("RGBA").resize((272 * k, 272 * k), Image.LANCZOS)
    mask = Image.new("L", logo.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, logo.width - 1, logo.height - 1), radius=40 * k, fill=255)
    logo.putalpha(ImageChops.multiply(logo.getchannel("A"), mask))
    glow = Image.new("L", img.size, 0)
    glow.paste(logo.getchannel("A"), (72 * k, 68 * k))
    img.paste(Image.new("RGB", img.size, (0, 0, 0)), (0, 0), glow.filter(ImageFilter.GaussianBlur(14 * k)).point(lambda v: v * 7 // 10))
    img.paste(logo, (72 * k, 64 * k), logo)
    write(img, (392 * k, 98 * k), "GOLDPERHOUR", title_font(94 * k), GOLD, blur=10)
    write(img, (396 * k, 228 * k), "See what your farming is worth, source by source,", text_font(34 * k), PALE)
    write(img, (396 * k, 276 * k), "and where all your gold is. Made for WoW: Forever", text_font(34 * k), PALE)
    return img.resize(BANNER, Image.LANCZOS)


class Stage:
    """The addon after three made-up weeks; every picture starts from here."""

    def __init__(self):
        self.client = Client(setup=scene.SETUP)
        scene.play(self.client)
        self.run = self.client.run
        self.run("NS.ui.frame:Hide(); GameTooltip:Hide()")

    def place(self, name, x, y, scale):
        """Puts a window with its upper left corner at x, y in screen units."""
        self.run(f'local f = {name}; f:SetScale({scale}); f:ClearAllPoints(); f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", {x / scale}, {-y / scale})')

    def size(self, name, scale):
        return self.client.lua.eval(f"{name}:GetWidth()") * scale, self.client.lua.eval(f"{name}:GetHeight()") * scale

    def dashboard(self, tab, scale=1.12, x=None, y=112):
        self.run(f'if not NS.Stats.GetFrame() then SlashCmdList.GOLDPERHOUR("stats") end; NS.Stats.Show("{tab}")')
        name = "NS.Stats.GetFrame()"
        width, _ = self.size(name, scale)
        self.place(name, (1366 - width) / 2 if x is None else x, y, scale)

    def picture(self, title, line, seed, moon):
        base = scenery(FULL, moon, seed)
        shade(base, "top", 0.3, 0.8)
        self.client.render(base)
        img = base.resize(SIZE, Image.LANCZOS)
        write(img, (SIZE[0] // 2, 26), title, title_font(46), GOLD, anchor="ma")
        write(img, (SIZE[0] // 2, 88), line, text_font(23), PALE, anchor="ma")
        return img


def hud():
    s = Stage()
    s.run("GoldPerHourDB.settings.tooltipItems = 3; NS.ui.frame:Show()")
    s.run("local f = NS.ui.frame; f:SetScale(1); f.scripts.OnEnter(f, true)")
    # The tooltip is as long as the session is rich: it gets the height under the title, the meter the rest.
    width, height = s.size("GameTooltip", 1)
    scale = min(1.15, 640 / height)
    hud_width, _ = s.size("NS.ui.frame", 1.45)
    left = (1366 - hud_width - 40 - width * scale) / 2
    s.place("NS.ui.frame", left, 230, 1.45)
    s.place("GameTooltip", left + hud_width + 40, 114, scale)
    return s.picture("Gold per hour, live", "A small meter with your loot by source. Hover it for the items behind every number", 7, (0.07, 0.8, 0.1))


def overview():
    s = Stage()
    s.dashboard("overview")
    return s.picture("Where the gold comes from", "Loot by category, auction house sales, vendor, quests, repairs: one table for the day, week or month", 19, (0.93, 0.3, 0.1))


def rates():
    s = Stage()
    s.dashboard("rates")
    return s.picture("Your rate over time", "Gold, XP, honor and reputation per hour, for this session or since the first day", 23, (0.07, 0.6, 0.09))


def wealth():
    s = Stage()
    s.dashboard("wealth")
    return s.picture("All your gold in one place", "Every character, the account bank and gold on its way by mail, as a curve over weeks", 31, (0.92, 0.55, 0.11))


def loot():
    s = Stage()
    s.dashboard("loot", scale=1.06, x=58)
    s.run('SlashCmdList.GOLDPERHOUR("tracker"); GoldPerHourDB.lootTracker.scope = "today"; SlashCmdList.GOLDPERHOUR("tracker show")')
    width, _ = s.size("NS.Stats.GetFrame()", 1.06)
    s.place("GoldPerHourLootTrackerFrame", 58 + width + 24, 112, 1.14)
    return s.picture("Know what is worth farming", "Top items, zones and runs in the dashboard; a loot tracker with every mob beside the game", 43, (0.5, 0.13, 0.1))


def auctions():
    s = Stage()
    s.dashboard("ah")
    return s.picture("The auction house, after the cut", "Sales read from your mail, purchases, lost deposits and what is still listed", 11, (0.08, 0.3, 0.12))


PICTURES = {"banner": banner, "1-hud": hud, "2-overview": overview, "3-per-hour": rates, "4-wealth": wealth, "5-loot": loot, "6-auctions": auctions}


def pack(img):
    out = io.BytesIO()
    img.save(out, "JPEG", quality=91, subsampling=0, optimize=True)
    return out.getvalue()


def differs(new, path):
    if not path.is_file():
        return True
    old = Image.open(path).convert("RGB")
    if old.size != new.size:
        return True
    # Compared after the same compression; single pixels and rounding do not count.
    packed = Image.open(io.BytesIO(pack(new))).convert("RGB")
    gap = np.asarray(ImageChops.difference(old, packed).convert("L"))
    return int((gap > 24).sum()) > 60


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("names", nargs="*", help="only these pictures")
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()
    if not (paint.ART / "FRIZQT__.TTF").is_file():
        sys.exit("build/gameart is missing: see docs/curseforge.md for what to export from the game.")
    STORE.mkdir(parents=True, exist_ok=True)
    changed = []
    for name, draw in PICTURES.items():
        if args.names and name not in args.names:
            continue
        img, path = draw().convert("RGB"), STORE / f"{name}.jpg"
        if differs(img, path):
            changed.append(path.name)
            if not args.check:
                path.write_bytes(pack(img))
    if paint.MISSING:
        sys.exit(f"not in build/gameart, so not painted: {', '.join(sorted(paint.MISSING))}")
    word = "would change" if args.check else "renewed"
    print(f"{word}: {', '.join(changed)}" if changed else "all pictures are up to date")


if __name__ == "__main__":
    main()
