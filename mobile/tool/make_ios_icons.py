"""Render opaque iOS app icons from the project's existing logo mark.

Requires Pillow. Run from any directory with: python mobile/tool/make_ios_icons.py
"""

import json
from pathlib import Path

from PIL import Image


MOBILE = Path(__file__).resolve().parents[1]
MARK = Image.open(MOBILE / "assets" / "logo-mark.png").convert("RGBA")
ICON_SET = MOBILE / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
manifest = json.loads((ICON_SET / "Contents.json").read_text(encoding="utf-8"))

for item in manifest["images"]:
    filename = item.get("filename")
    if not filename:
        continue
    points = float(item["size"].split("x")[0])
    scale = float(item.get("scale", "1x").removesuffix("x"))
    size = round(points * scale)
    background = Image.new("RGB", (size, size), "#07100C")
    inset = round(size * 0.06)
    mark = MARK.resize((size - inset * 2, size - inset * 2), Image.Resampling.LANCZOS)
    background.paste(mark, (inset, inset), mark)
    background.save(ICON_SET / filename, format="PNG", optimize=True)

print(f"Updated {len(manifest['images'])} iOS app icons")
