"""Render the 泡泡漫画 logo to Android and Flutter PNGs without dependencies."""

from pathlib import Path
import struct
import zlib

PROJECT = Path(__file__).resolve().parents[2]
ANDROID_RES = PROJECT / 'mobile' / 'android' / 'app' / 'src' / 'main' / 'res'
BRAND = PROJECT / 'public' / 'brand'
FLUTTER_ASSETS = PROJECT / 'mobile' / 'assets'
SIZES = {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}
ACID = (184, 255, 61, 255)     # #B8FF3D
INK = (7, 16, 12, 255)         # #07100C
CLEAR = (0, 0, 0, 0)
PANEL_GUTTER = [(72, 44), (77, 44), (69, 70), (64, 70)]


def rounded_rect(x, y, left, top, right, bottom, radius):
    nearest_x = max(left + radius, min(x, right - radius))
    nearest_y = max(top + radius, min(y, bottom - radius))
    return (x - nearest_x) ** 2 + (y - nearest_y) ** 2 <= radius ** 2


def polygon(x, y, points):
    inside = False
    previous = points[-1]
    for current in points:
        x1, y1 = previous
        x2, y2 = current
        if (y1 > y) != (y2 > y) and x < (x2 - x1) * (y - y1) / (y2 - y1) + x1:
            inside = not inside
        previous = current
    return inside


def color(x, y):
    if not rounded_rect(x, y, 0, 0, 128, 128, 28):
        return CLEAR
    p_outer = ((34 <= x <= 76 and 27 <= y <= 84) or
               ((x - 76) / 29) ** 2 + ((y - 55.5) / 28.5) ** 2 <= 1 or
               (34 <= x <= 58 and 27 <= y <= 105))
    if p_outer:
        if rounded_rect(x, y, 56, 44, 90, 70, 7) and not polygon(x, y, PANEL_GUTTER):
            return ACID
        return INK
    return ACID


def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)


def icon(size):
    raw = bytearray()
    offsets = (1 / 6, 1 / 2, 5 / 6)
    for row in range(size):
        raw.append(0)
        for col in range(size):
            samples = [color(128 * (col + dx) / size, 128 * (row + dy) / size)
                       for dy in offsets for dx in offsets]
            alpha = sum(pixel[3] for pixel in samples) / len(samples)
            if alpha:
                rgb = [round(sum(pixel[channel] * pixel[3] for pixel in samples) /
                             (len(samples) * alpha)) for channel in range(3)]
            else:
                rgb = [0, 0, 0]
            raw.extend((*rgb, round(alpha)))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))


for density, size in SIZES.items():
    target = ANDROID_RES / f'mipmap-{density}' / 'ic_launcher.png'
    target.write_bytes(icon(size))
    print(target)

FLUTTER_ASSETS.mkdir(exist_ok=True)
for target, size in [(BRAND / 'logo-mark.png', 512), (FLUTTER_ASSETS / 'logo-mark.png', 128)]:
    target.write_bytes(icon(size))
    print(target)
