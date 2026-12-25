# CurseForge project page

Texts and pictures of the project page. CurseForge has no interface for them, so they are updated by hand; the releases
themselves are uploaded by `release.yml`.

| Field | Value |
| --- | --- |
| Project | GoldPerHour Forever (ID 1834129) |
| Summary | Gold per hour and a full gold dashboard for WoW: Forever. Splits income by source (herbs, mining, dungeons and more) and tracks loot, auction house sales, cashflow and account wealth. |
| License | GNU General Public License version 3 (GPLv3) |
| Logo | `logo.png` |
| Game version | World of Warcraft: Forever (Interface 16001) |

## Description and pictures

The text is in `curseforge-description.md`, the banner and the pictures are in `store/`. `just store` renews them,
`just store-status` says what changed since the last release.

1. **Images tab:** upload `1-hud.jpg` to `6-auctions.jpg`.
2. **Description:** switch the editor to Markdown and paste the text. Its pictures come from this repository (branch
   `main`), so they are up to date after every push without touching the page.
3. If CurseForge does not show pictures from outside, replace the address of each one with that of the uploaded picture
   (open it in the Images tab, copy the image address). Upload `banner.jpg` there as well in that case.

## What the pictures need

`scripts/store_images.py` runs the addon in a simulated client (`scripts/store/`): `layout.lua` places the frames,
`paint.py` draws them, `scene.py` plays three made-up weeks. The font and the icons of the game are not part of this
repository. Export them from your own installation into `build/gameart/` (ignored by git):

- `FRIZQT__.TTF`, the font of the game
- `icons/<texture name in lower case>.png` for every icon the pictures use

The script names the ones that are missing.
