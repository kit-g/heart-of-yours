"""Renders the eval fixtures: handwritten-looking workout logs, with the JSON
each one should read as. Run from the package root:

    python3 tool/fixtures.py

Writes example/assets/fixtures/<id>.png and .json. The text is made up
here; nothing is photographed.
"""
import json
import math
import os
import random
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

OUT = os.path.join(os.getcwd(), "example", "assets", "fixtures")
SUP = "/System/Library/Fonts/Supplemental/"
SYS = "/System/Library/Fonts/"

FONTS = {
    "bradley": SUP + "Bradley Hand Bold.ttf",
    "noteworthy": SYS + "Noteworthy.ttc",
    "chalkduster": SUP + "Chalkduster.ttf",
    "marker": SYS + "MarkerFelt.ttc",
    "chalkboard": SUP + "ChalkboardSE.ttc",
    "snell": SUP + "SnellRoundhand.ttc",
}


def s(reps, weight=None, unit="none", seconds=None):
    return {"reps": reps, "weight": weight, "unit": unit, "seconds": seconds}


# (id, font, look, lines, expected exercises)
CASES = [
    ("01-bench-sets", "bradley", "paper",
     ["Mon 3 Nov", "Bench press 60kg 3x8", "Lat pulldown 50kg 3x10"],
     [{"name": "Bench press", "sets": [s(8, 60, "kg")] * 3},
      {"name": "Lat pulldown", "sets": [s(10, 50, "kg")] * 3}]),
    ("02-squat-pyramid", "noteworthy", "paper",
     ["Squat", "100 x 5", "100 x 5", "105 x 3"],
     [{"name": "Squat", "sets": [s(5, 100), s(5, 100), s(3, 105)]}]),
    ("03-ohp-slashes", "marker", "paper",
     ["OHP 40 kg 5/5/4", "Dips 10/8/8"],
     [{"name": "OHP", "sets": [s(5, 40, "kg"), s(5, 40, "kg"), s(4, 40, "kg")]},
      {"name": "Dips", "sets": [s(10), s(8), s(8)]}]),
    ("04-pounds", "bradley", "paper",
     ["Deadlift 225 lb x 5", "Deadlift 245 lb x 3", "Row 135 lb 3x8"],
     [{"name": "Deadlift", "sets": [s(5, 225, "lb"), s(3, 245, "lb")]},
      {"name": "Row", "sets": [s(8, 135, "lb")] * 3}]),
    ("05-whiteboard", "chalkduster", "board",
     ["WOD", "Front squat 3x5 @ 70", "Pull-ups 4x6"],
     [{"name": "Front squat", "sets": [s(5, 70)] * 3},
      {"name": "Pull-ups", "sets": [s(6)] * 4}]),
    ("06-rdl-commas", "chalkboard", "paper",
     ["RDL 80kg: 10, 10, 9", "Leg curl 35kg: 12, 12"],
     [{"name": "RDL", "sets": [s(10, 80, "kg"), s(10, 80, "kg"), s(9, 80, "kg")]},
      {"name": "Leg curl", "sets": [s(12, 35, "kg"), s(12, 35, "kg")]}]),
    ("07-three-lifts", "noteworthy", "paper",
     ["Incline DB press 22.5 x 10 x 3", "Cable fly 15 x 12 x 2", "Plank 3 x 60s"],
     [{"name": "Incline DB press", "sets": [s(10, 22.5)] * 3},
      {"name": "Cable fly", "sets": [s(12, 15)] * 2},
      {"name": "Plank", "sets": [s(None, seconds=60)] * 3}]),
    ("08-snell-hard", "snell", "paper",
     ["Bench Press 70kg 5x5", "Barbell curl 30kg 3x10"],
     [{"name": "Bench Press", "sets": [s(5, 70, "kg")] * 5},
      {"name": "Barbell curl", "sets": [s(10, 30, "kg")] * 3}]),
    ("09-crossed-out", "marker", "paper",
     ["Squat 120 x 3", "Squat 125 x 2", "Leg press 200 x 12"],
     [{"name": "Squat", "sets": [s(3, 120), s(2, 125)]},
      {"name": "Leg press", "sets": [s(12, 200)]}]),
    ("10-board-mixed", "chalkduster", "board",
     ["1. Back squat 5x5 100kg", "2. Bench 5x5 75kg", "3. Row 5x5 60kg"],
     [{"name": "Back squat", "sets": [s(5, 100, "kg")] * 5},
      {"name": "Bench", "sets": [s(5, 75, "kg")] * 5},
      {"name": "Row", "sets": [s(5, 60, "kg")] * 5}]),
]


def render(case_id, font_key, look, lines, rng):
    w, h = 1200, 300 + 150 * len(lines)
    if look == "board":
        bg, ink = (38, 52, 46), (236, 236, 228)
    else:
        bg, ink = (250, 247, 238), (24, 34, 92)
    img = Image.new("RGB", (w, h), bg)
    d = ImageDraw.Draw(img)
    if look == "paper":
        for y in range(150, h, 75):
            d.line([(0, y), (w, y)], fill=(190, 205, 230), width=2)
        d.line([(110, 0), (110, h)], fill=(230, 160, 160), width=2)
    font = ImageFont.truetype(FONTS[font_key], 72)
    y = 110
    for line in lines:
        # every character a little off its line, as a hand writes
        x = 150 + rng.randint(-10, 10)
        for ch in line:
            dy = rng.randint(-4, 4)
            d.text((x, y + dy), ch, font=font, fill=ink)
            x += d.textlength(ch, font=font) + rng.uniform(-1.5, 2.5)
        y += 150
    if case_id == "09-crossed-out":
        # a set written and crossed out: it isn't one
        d.text((150, y), "Squat 130 x 1", font=font, fill=ink)
        d.line([(140, y + 50), (720, y + 40)], fill=ink, width=8)
    img = img.rotate(rng.uniform(-3, 3), expand=True, fillcolor=bg, resample=Image.BICUBIC)
    img = img.filter(ImageFilter.GaussianBlur(0.8))
    return img


def main():
    os.makedirs(OUT, exist_ok=True)
    rng = random.Random(912)
    for case_id, font, look, lines, expected in CASES:
        render(case_id, font, look, lines, rng).save(os.path.join(OUT, case_id + ".png"))
        with open(os.path.join(OUT, case_id + ".json"), "w") as f:
            json.dump({"lines": lines, "exercises": expected}, f, indent=1)
    print(len(CASES), "fixtures in", OUT)


if __name__ == "__main__":
    sys.exit(main())
