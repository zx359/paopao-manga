"""Create a deterministic, small CBZ with varied natural page heights.

No external image library is needed. The colored pages use distinctive band
counts so chapter/page order is visible in emulator recordings.
"""

from __future__ import annotations

import hashlib
import json
import struct
import zlib
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo


WIDTH = 480
PAGES = [
    ("Chapter 1", "1.png", 720, (185, 54, 72), 1),
    ("Chapter 1", "2.png", 1450, (44, 138, 105), 2),
    ("Chapter 1", "10.png", 480, (57, 91, 189), 3),
    ("Chapter 2", "1.png", 1080, (200, 138, 49), 4),
    ("Chapter 2", "2.png", 600, (131, 67, 166), 5),
    ("Chapter 2", "10.png", 1280, (51, 145, 162), 6),
    ("Chapter 10", "1.png", 520, (178, 76, 111), 7),
    ("Chapter 10", "2.png", 1500, (105, 139, 55), 8),
    ("Chapter 10", "10.png", 760, (130, 91, 51), 9),
]


def chunk(kind: bytes, payload: bytes) -> bytes:
    return (
        struct.pack(">I", len(payload))
        + kind
        + payload
        + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF)
    )


def png(height: int, color: tuple[int, int, int], bars: int) -> bytes:
    rows = bytearray()
    for y in range(height):
        rows.append(0)  # PNG filter: None.
        for x in range(WIDTH):
            # White outer border and numbered white bars near both edges.
            marked = x < 7 or x >= WIDTH - 7 or y < 7 or y >= height - 7
            for line in range(bars):
                if 24 + line * 16 <= y < 31 + line * 16 and 35 <= x < 220:
                    marked = True
            rows.extend((245, 245, 234) if marked else color)
    header = struct.pack(">IIBBBBB", WIDTH, height, 8, 2, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(bytes(rows), level=9))
        + chunk(b"IEND", b"")
    )


def main() -> None:
    target = Path(__file__).with_name("continuous-reader-varied-heights.cbz")
    manifest = []
    with ZipFile(target, "w", ZIP_DEFLATED) as archive:
        for chapter, filename, height, color, bars in PAGES:
            name = f"{chapter}/{filename}"
            data = png(height, color, bars)
            info = ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = ZIP_DEFLATED
            archive.writestr(info, data)
            manifest.append(
                {
                    "name": name,
                    "width": WIDTH,
                    "height": height,
                    "sha256": hashlib.sha256(data).hexdigest(),
                }
            )
    target.with_suffix(".json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(f"{target} {target.stat().st_size} bytes")
    print(f"SHA-256 {hashlib.sha256(target.read_bytes()).hexdigest()}")


if __name__ == "__main__":
    main()
