#!/usr/bin/env python3
"""Draws the pictures other apps show for the site: the preview card when the link is
pasted in Slack, iMessage or WhatsApp (og.png), and the little icon next to it
(apple-touch-icon.png, favicon.png). Change the colours or words here, then run:

    python3 scripts/make_share_images.py

Needs Pillow (pip3 install pillow). Writes into site/.
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

SITE = Path(__file__).resolve().parent.parent / "site"
BG, INK, MUTED, FAINT = (15, 15, 14), (244, 243, 239), (168, 166, 159), (117, 115, 108)
ACCENT, ON_ACCENT = (245, 203, 74), (22, 22, 22)
FONT = "/System/Library/Fonts/SFNS.ttf"
S = 2  # drawn at twice the size, then scaled down, for smooth edges


def font(size, weight):
    f = ImageFont.truetype(FONT, size * S)
    try:
        f.set_variation_by_name(weight)
    except Exception:
        pass
    return f


def ball(draw, cx, cy, r):
    """The yellow ball with the voice inside, as on the page."""
    draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=ACCENT)
    heights = [0.34, 0.66, 0.94, 0.56, 0.31]  # same rhythm as the page's five bars
    w, gap = r * 0.16, r * 0.125
    x = cx - (5 * w + 4 * gap) / 2
    for h in heights:
        hh = r * h
        draw.rounded_rectangle([x, cy - hh / 2, x + w, cy + hh / 2], radius=w / 2, fill=ON_ACCENT)
        x += w + gap


def centred(draw, y, text, f, fill):
    w = draw.textlength(text, font=f)
    draw.text(((1200 * S - w) / 2, y), text, font=f, fill=fill)


def card():
    img = Image.new("RGB", (1200 * S, 630 * S), BG)
    d = ImageDraw.Draw(img)
    # a soft glow of the accent behind the ball
    glow = Image.new("RGB", img.size, BG)
    gd = ImageDraw.Draw(glow)
    for i in range(40, 0, -1):
        t = i / 40
        c = tuple(int(BG[k] + (ACCENT[k] - BG[k]) * 0.10 * (1 - t)) for k in range(3))
        r = (90 + 140 * t) * S
        gd.ellipse([600 * S - r, 215 * S - r, 600 * S + r, 215 * S + r], fill=c)
    img.paste(glow)
    d = ImageDraw.Draw(img)
    ball(d, 600 * S, 215 * S, 92 * S)
    centred(d, 345 * S, "Verba.", font(92, "Bold"), INK)
    centred(d, 462 * S, "Hold a key. Talk. It's written.", font(40, "Semibold"), MUTED)
    centred(d, 540 * S, "Free and open source dictation for the Mac", font(26, "Regular"), FAINT)
    img.resize((1200, 630), Image.LANCZOS).save(SITE / "og.png", optimize=True)


def icon(size, name, rounded):
    img = Image.new("RGBA", (size * S, size * S), (0, 0, 0, 0) if not rounded else BG + (255,))
    d = ImageDraw.Draw(img)
    r = size * S / 2 * (0.78 if rounded else 0.97)
    ball(d, size * S / 2, size * S / 2, r)
    img.resize((size, size), Image.LANCZOS).save(SITE / name, optimize=True)


if __name__ == "__main__":
    card()
    icon(180, "apple-touch-icon.png", rounded=True)
    icon(64, "favicon.png", rounded=False)
    print("Wrote og.png, apple-touch-icon.png, favicon.png in", SITE)
