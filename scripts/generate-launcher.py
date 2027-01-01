#!/usr/bin/env python3
"""Generate Android launcher icons from the approved raster artwork.

Source: docs/assets/launcher-icon.webp (2048x2048 generated artwork: slim
white-line remote + Apple mark on an indigo-to-cyan gradient tile with
white corners). The previous Frost design was an SVG converted to vector
drawables; the approved artwork is a bitmap, so this script now produces:

- adaptive icon: gradient background layer + foreground layer with the
  tile scaled to 86% so the remote and Apple mark stay inside the
  circular/squircle safe zone on every launcher mask;
- legacy mipmap PNGs (rounded-square and round) for pre-adaptive devices.

Generation needs Pillow. `--check` is stdlib-only (hash manifest), so CI
can verify freshness without Pillow installed.
"""
import argparse
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "docs/assets/launcher-icon.webp"
RES = ROOT / "android/app/src/main/res"
MANIFEST = ROOT / "scripts/launcher-manifest.json"
DENSITIES = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
ADAPTIVE = 432  # 108dp at xxxhdpi
FOREGROUND_SCALE = 0.86


def outputs():
    files = [
        RES / "drawable-xxxhdpi/ic_launcher_background.png",
        RES / "drawable-xxxhdpi/ic_launcher_foreground.png",
        ROOT / "docs/assets/launcher-icon.png",
    ]
    for density in DENSITIES:
        files.append(RES / f"mipmap-{density}/ic_launcher.png")
        files.append(RES / f"mipmap-{density}/ic_launcher_round.png")
    return files


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check():
    if not MANIFEST.is_file():
        raise SystemExit("Launcher manifest missing; run generate-launcher.py")
    manifest = json.loads(MANIFEST.read_text())
    if manifest.get("source") != digest(SOURCE):
        raise SystemExit("Launcher source changed; run generate-launcher.py")
    for rel, expected in manifest["files"].items():
        path = ROOT / rel
        if not path.is_file() or digest(path) != expected:
            raise SystemExit(f"Launcher resource is stale: {rel}")
    print("Verified launcher icons")


def is_white(pixel):
    return min(pixel[:3]) > 242


def load_tile():
    from PIL import Image

    image = Image.open(SOURCE).convert("RGB")
    # Bounding box of the gradient tile (everything that is not white).
    mask = image.convert("L").point(lambda v: 0 if v > 242 else 255)
    box = mask.getbbox()
    tile = image.crop(box)
    # Square it up (artwork is square; guard against a 1px crop skew).
    side = min(tile.size)
    tile = tile.crop((0, 0, side, side))
    # Fill the white rounded corners by stretching edge pixels outward so
    # the tile is a full-bleed gradient square for the adaptive layers.
    px = tile.load()
    w, h = tile.size
    for y in range(h):
        row = [px[x, y] for x in range(w)]
        solid = [x for x in range(w) if not is_white(row[x])]
        if not solid:
            continue
        first, last = solid[0], solid[-1]
        for x in range(first):
            px[x, y] = row[first]
        for x in range(last + 1, w):
            px[x, y] = row[last]
    return tile


def gradient_background(tile, size):
    from PIL import Image

    def corner(box):
        region = tile.crop(box).resize((1, 1))
        return region.getpixel((0, 0))

    w, h = tile.size
    top_left = corner((0, 0, w // 8, h // 8))
    bottom_right = corner((w - w // 8, h - h // 8, w, h))
    # Diagonal linear gradient matching the artwork's indigo -> cyan.
    small = Image.new("RGB", (64, 64))
    sp = small.load()
    for y in range(64):
        for x in range(64):
            t = (x + y) / 126
            sp[x, y] = tuple(
                round(top_left[i] + (bottom_right[i] - top_left[i]) * t)
                for i in range(3)
            )
    return small.resize((size, size), Image.BICUBIC)


def masked(tile, size, round_icon):
    from PIL import Image, ImageDraw

    icon = tile.resize((size, size), Image.LANCZOS).convert("RGBA")
    mask = Image.new("L", (size * 4, size * 4), 0)
    draw = ImageDraw.Draw(mask)
    if round_icon:
        draw.ellipse((0, 0, size * 4, size * 4), fill=255)
    else:
        draw.rounded_rectangle(
            (0, 0, size * 4, size * 4), radius=int(size * 4 * 0.22), fill=255
        )
    icon.putalpha(mask.resize((size, size), Image.LANCZOS))
    return icon


def generate():
    from PIL import Image

    tile = load_tile()
    for path in outputs():
        path.parent.mkdir(parents=True, exist_ok=True)

    gradient_background(tile, ADAPTIVE).save(
        RES / "drawable-xxxhdpi/ic_launcher_background.png"
    )
    inner = round(ADAPTIVE * FOREGROUND_SCALE)
    foreground = Image.new("RGBA", (ADAPTIVE, ADAPTIVE), (0, 0, 0, 0))
    foreground.paste(
        tile.resize((inner, inner), Image.LANCZOS).convert("RGBA"),
        ((ADAPTIVE - inner) // 2, (ADAPTIVE - inner) // 2),
    )
    foreground.save(RES / "drawable-xxxhdpi/ic_launcher_foreground.png")

    for density, size in DENSITIES.items():
        masked(tile, size, False).save(RES / f"mipmap-{density}/ic_launcher.png")
        masked(tile, size, True).save(
            RES / f"mipmap-{density}/ic_launcher_round.png"
        )

    # README preview keeps the rounded-tile look.
    masked(tile, 512, False).save(ROOT / "docs/assets/launcher-icon.png")

    manifest = {
        "source": digest(SOURCE),
        "files": {
            str(path.relative_to(ROOT)): digest(path) for path in outputs()
        },
    }
    MANIFEST.write_text(json.dumps(manifest, indent=2) + "\n")
    print("Generated launcher icons")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if args.check:
        check()
    else:
        generate()
