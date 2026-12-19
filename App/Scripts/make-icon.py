#!/usr/bin/env python3
"""Dessine l'icône de l'app (dessin original : bouclier et cadenas).

Produit les PNG du catalogue App/LockApp/Assets.xcassets/AppIcon.appiconset.
Dépendance : Pillow (outil de développement, non embarqué dans l'app).
Utilisation : python3 App/Scripts/make-icon.py
"""
import json
import os

from PIL import Image, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "LockApp", "Assets.xcassets", "AppIcon.appiconset")
S = 4096  # dessin en 4x, réduit ensuite (anticrénelage)


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(len(a)))


def vertical_gradient(size, top, bottom):
    gradient = Image.new("RGBA", (1, 256))
    for y in range(256):
        gradient.putpixel((0, y), lerp(top, bottom, y / 255) + (255,))
    return gradient.resize(size, Image.BICUBIC)


def shield_polygon(cx, top, width, height, steps=120):
    """Bouclier : bord supérieur légèrement creusé, côtés droits, pointe arrondie."""
    half = width / 2
    side_end = top + height * 0.45
    points = []
    # bord supérieur : légèrement creusé au milieu
    for i in range(steps + 1):
        t = i / steps
        dip = (1 - (2 * t - 1) ** 2) * height * 0.04
        points.append((cx - half + width * t, top + dip))
    # côté droit puis courbe vers la pointe
    points.append((cx + half, side_end))
    for i in range(1, steps + 1):
        t = i / steps
        # courbe de Bézier quadratique : côté droit -> pointe
        p0 = (cx + half, side_end)
        p1 = (cx + half, top + height * 0.82)
        p2 = (cx, top + height)
        x = (1 - t) ** 2 * p0[0] + 2 * (1 - t) * t * p1[0] + t ** 2 * p2[0]
        y = (1 - t) ** 2 * p0[1] + 2 * (1 - t) * t * p1[1] + t ** 2 * p2[1]
        points.append((x, y))
    for i in range(1, steps + 1):
        t = i / steps
        p0 = (cx, top + height)
        p1 = (cx - half, top + height * 0.82)
        p2 = (cx - half, side_end)
        x = (1 - t) ** 2 * p0[0] + 2 * (1 - t) * t * p1[0] + t ** 2 * p2[0]
        y = (1 - t) ** 2 * p0[1] + 2 * (1 - t) * t * p1[1] + t ** 2 * p2[1]
        points.append((x, y))
    return points


def draw_icon():
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    # Grille macOS : corps de 824/1024 centré, coins arrondis.
    inset = S * 100 / 1024
    body = (inset, inset, S - inset, S - inset)
    radius = S * 185 / 1024

    # Ombre portée discrète.
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        (body[0], body[1] + S * 0.012, body[2], body[3] + S * 0.012), radius, fill=(0, 0, 0, 90))
    canvas = Image.alpha_composite(canvas, shadow.filter(ImageFilter.GaussianBlur(S * 0.018)))

    # Fond : dégradé bleu nuit vers bleu vif.
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).rounded_rectangle(body, radius, fill=255)
    background = vertical_gradient((S, S), (46, 120, 255), (18, 52, 160))
    canvas.paste(background, (0, 0), mask)

    # Reflet doux en haut.
    gloss = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(gloss).ellipse((S * 0.05, -S * 0.55, S * 0.95, S * 0.42), fill=(255, 255, 255, 28))
    gloss_masked = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    gloss_masked.paste(gloss, (0, 0), mask)
    canvas = Image.alpha_composite(canvas, gloss_masked)

    # Bouclier blanc avec légère ombre.
    cx = S / 2
    shield_top = S * 0.235
    shield = shield_polygon(cx, shield_top, S * 0.50, S * 0.56)
    shield_shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(shield_shadow).polygon([(x, y + S * 0.012) for x, y in shield], fill=(0, 20, 80, 110))
    canvas = Image.alpha_composite(canvas, shield_shadow.filter(ImageFilter.GaussianBlur(S * 0.012)))
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    draw.polygon(shield, fill=(250, 252, 255, 255))

    # Cadenas bleu au centre du bouclier.
    blue = (28, 78, 205, 255)
    lock_w, lock_h = S * 0.20, S * 0.15
    lock_x0 = cx - lock_w / 2
    lock_y0 = S * 0.505
    stroke = S * 0.032
    arc_w = lock_w * 0.66
    arc_box = (cx - arc_w / 2, lock_y0 - arc_w * 0.62, cx + arc_w / 2, lock_y0 + arc_w * 0.38)
    draw.arc(arc_box, 180, 360, fill=blue, width=round(stroke))
    draw.rectangle((arc_box[0], lock_y0 - arc_w * 0.12, arc_box[0] + stroke, lock_y0 + S * 0.01), fill=blue)
    draw.rectangle((arc_box[2] - stroke, lock_y0 - arc_w * 0.12, arc_box[2], lock_y0 + S * 0.01), fill=blue)
    draw.rounded_rectangle((lock_x0, lock_y0, lock_x0 + lock_w, lock_y0 + lock_h), S * 0.025, fill=blue)
    # Trou de serrure.
    hole_r = S * 0.017
    hole_cy = lock_y0 + lock_h * 0.42
    draw.ellipse((cx - hole_r, hole_cy - hole_r, cx + hole_r, hole_cy + hole_r), fill=(250, 252, 255, 255))
    draw.rectangle((cx - hole_r * 0.42, hole_cy, cx + hole_r * 0.42, hole_cy + lock_h * 0.30), fill=(250, 252, 255, 255))

    return Image.alpha_composite(canvas, layer)


def main():
    os.makedirs(OUT, exist_ok=True)
    master = draw_icon()
    entries = []
    for points in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            pixels = points * scale
            name = f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png"
            master.resize((pixels, pixels), Image.LANCZOS).save(os.path.join(OUT, name), optimize=True)
            entries.append({"idiom": "mac", "size": f"{points}x{points}", "scale": f"{scale}x", "filename": name})
    with open(os.path.join(OUT, "Contents.json"), "w") as f:
        json.dump({"images": entries, "info": {"author": "xcode", "version": 1}}, f, indent=2)
    with open(os.path.join(OUT, "..", "Contents.json"), "w") as f:
        json.dump({"info": {"author": "xcode", "version": 1}}, f, indent=2)
    print("Icône écrite dans", os.path.normpath(OUT))


if __name__ == "__main__":
    main()
