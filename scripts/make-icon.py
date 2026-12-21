#!/usr/bin/env python3
"""Renders Kipless.icns's source artwork into the AppIcon asset catalog.

Kipless is a menu bar utility. Its app icon pairs a macOS rounded square
with a centered bolt; the menu bar keeps its system symbol.

Run from the repository root:

    python3 scripts/make-icon.py
"""

from __future__ import annotations

import math
import pathlib

from PIL import Image, ImageDraw, ImageFilter

OUT = pathlib.Path("Kipless/Assets.xcassets/AppIcon.appiconset")

# Rendered once at high resolution and scaled down, so the squircle edge and the
# bolt's diagonals are antialiased properly at 16pt.
MASTER = 4096

# macOS icons sit in an 824x824 rounded square on a 1024x1024 canvas.
INSET = 100 / 1024
CORNER = 185.4 / 824

TOP = (0x7A, 0x6B, 0xFF)
BOTTOM = (0x38, 0x2B, 0xC4)

# Preserve the original bolt's four elbow points and overall proportions.
# Center the two tips as a mirrored pair under a 180-degree rotation.
BOLT_HALF = [(0.044, -0.250), (0.040, -0.030), (0.160, -0.030)]
BOLT = BOLT_HALF + [(-x, -y) for x, y in BOLT_HALF]
BOLT_CORNER_CUT = 0.004
BOLT_ROTATION_DEGREES = 5

SIZES = {
    "icon_16x16.png": 16,
    "icon_16x16@2x.png": 32,
    "icon_32x32.png": 32,
    "icon_32x32@2x.png": 64,
    "icon_128x128.png": 128,
    "icon_128x128@2x.png": 256,
    "icon_256x256.png": 256,
    "icon_256x256@2x.png": 512,
    "icon_512x512.png": 512,
    "icon_512x512@2x.png": 1024,
}


def vertical_gradient(size: int, top: tuple, bottom: tuple) -> Image.Image:
    gradient = Image.new("RGB", (1, size))
    for y in range(size):
        t = y / max(1, size - 1)
        gradient.putpixel(
            (0, y),
            tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)),
        )
    return gradient.resize((size, size), Image.Resampling.NEAREST)


def squircle_mask(size: int) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    inset = round(INSET * size)
    radius = round(CORNER * (size - 2 * inset))
    ImageDraw.Draw(mask).rounded_rectangle(
        (inset, inset, size - inset - 1, size - inset - 1),
        radius=radius,
        fill=255,
    )
    return mask


def white_layer(alpha: Image.Image) -> Image.Image:
    """A white RGBA layer that fades in and out with `alpha`."""
    layer = Image.new("RGBA", alpha.size, (255, 255, 255, 0))
    layer.putalpha(alpha)
    return layer


def black_layer(alpha: Image.Image) -> Image.Image:
    """A black RGBA layer that fades in and out with `alpha`."""
    layer = Image.new("RGBA", alpha.size, (0, 0, 0, 0))
    layer.putalpha(alpha)
    return layer


def rounded_bolt(size: int) -> list[tuple[float, float]]:
    """Ease the corners so the cut ends still read cleanly at Dock sizes."""
    center = (size - 1) / 2
    radians = math.radians(BOLT_ROTATION_DEGREES)
    cosine, sine = math.cos(radians), math.sin(radians)
    # Canvas y grows downwards, so a positive angle is clockwise.
    points = [
        (center + (cosine * x - sine * y) * size,
         center + (sine * x + cosine * y) * size)
        for x, y in BOLT
    ]
    rounded = []
    for i, vertex in enumerate(points):
        def towards(other: tuple[float, float]) -> tuple[float, float]:
            d = math.dist(vertex, other)
            t = min(0.30, size * BOLT_CORNER_CUT / d)
            return tuple(a + t * (b - a) for a, b in zip(vertex, other))

        start = towards(points[i - 1])
        end = towards(points[(i + 1) % len(points)])
        for j in range(9):
            t = j / 8
            u = 1 - t
            rounded.append(
                tuple(u * u * a + 2 * u * t * b + t * t * c
                      for a, b, c in zip(start, vertex, end))
            )
    return rounded


def render_master() -> Image.Image:
    size = MASTER

    # Base: vertical gradient, built full-bleed. The macOS rounded square is
    # applied as the final alpha, so nothing painted afterwards can spill into
    # the transparent corners.
    icon = vertical_gradient(size, TOP, BOTTOM).convert("RGBA")

    # Soft light from the top, the way the macOS icon grid is lit.
    gloss = Image.new("L", (size, size), 0)
    gloss_draw = ImageDraw.Draw(gloss)
    for y in range(size // 2):
        gloss_draw.line([(0, y), (size, y)], fill=round(26 * (1 - y / (size / 2))))
    icon = Image.alpha_composite(icon, white_layer(gloss))

    mark = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mark).polygon(rounded_bolt(size), fill=255)

    # Keep the depth of the original icon without pulling the mark off-center.
    shadow = mark.point(lambda pixel: round(pixel * 90 / 255))
    shadow = shadow.filter(ImageFilter.GaussianBlur(size * 0.012))
    icon = Image.alpha_composite(icon, black_layer(shadow))
    icon = Image.alpha_composite(icon, white_layer(mark))

    icon.putalpha(squircle_mask(size))
    return icon


def main() -> None:
    master = render_master()
    OUT.mkdir(parents=True, exist_ok=True)
    for name, size in SIZES.items():
        master.resize((size, size), Image.Resampling.LANCZOS).save(OUT / name)
    print(f"wrote {len(SIZES)} images to {OUT}")


if __name__ == "__main__":
    main()
