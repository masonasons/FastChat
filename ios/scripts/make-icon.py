#!/usr/bin/env python3
"""Draws FastChat's app icon: a speech bubble with a lightning bolt in it, on a
violet ground.

    python3 ios/scripts/make-icon.py   (needs Pillow)

Writes ios/FastChat/Assets.xcassets/AppIcon.appiconset/AppIcon.png, 1024 pixels
square with no transparency, as the App Store wants it. Replace the PNG with
other artwork of the same size whenever there is some.
"""
import os
from PIL import Image, ImageDraw

SIZE = 1024
SCALE = 4  # drawn large and shrunk, for smooth edges
big = SIZE * SCALE
image = Image.new("RGB", (big, big))
draw = ImageDraw.Draw(image)


def s(v):
    return round(v * SCALE)


# The ground: violet, deeper towards the bottom right
top, bottom = (124, 77, 255), (49, 27, 146)
for y in range(big):
    t = y / (big - 1)
    draw.line([(0, y), (big, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))

# The speech bubble, with its tail at the bottom left
white = (255, 255, 255)
draw.rounded_rectangle([s(170), s(210), s(854), s(730)], radius=s(150), fill=white)
draw.polygon([(s(300), s(690)), (s(250), s(860)), (s(440), s(715))], fill=white)

# The lightning bolt, in the ground's violet
bolt = [(560, 270), (370, 500), (500, 500), (450, 670), (660, 430), (525, 430), (590, 270)]
draw.polygon([(s(x), s(y)) for x, y in bolt], fill=(98, 55, 230))

image = image.resize((SIZE, SIZE), Image.LANCZOS)
here = os.path.dirname(os.path.abspath(__file__))
out = os.path.join(here, "..", "FastChat", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png")
image.save(out)
print("Wrote", os.path.normpath(out))
