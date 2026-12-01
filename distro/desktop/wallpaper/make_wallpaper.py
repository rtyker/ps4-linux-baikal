#!/usr/bin/env python3
# Generates the default desktop wallpaper (original artwork): rainy cyberpunk street at night,
# neon signs, fog and reflections. Deterministic. Usage: make_wallpaper.py [out.png] [WxH]
import random, sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageChops

OUT = sys.argv[1] if len(sys.argv) > 1 else "ps4-baikal-cyberpunk.png"
W, H = map(int, (sys.argv[2] if len(sys.argv) > 2 else "1920x1080").split("x"))
rnd = random.Random(2077)
FONT = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
MONO = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
NEON = [(255, 43, 214), (0, 229, 255), (255, 170, 40), (140, 80, 255), (60, 255, 170)]
GROUND = int(H * 0.80)


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def rgba(c, a):
    return c + (a,)


img = Image.new("RGB", (W, H))
d = ImageDraw.Draw(img)
for y in range(H):  # smoggy sky: teal-black top -> magenta haze low
    t = y / H
    d.line([(0, y), (W, y)], fill=lerp((10, 14, 34), (110, 24, 90), min(1, t * 1.2)))

glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))   # everything that emits light
gd = ImageDraw.Draw(glow)


def tower(x0, w, top, base_col, depth):
    d.rectangle([x0, top, x0 + w, GROUND], fill=base_col)
    # window grid
    for wy in range(top + 12, GROUND - 10, 16 - depth * 3):
        for wx in range(x0 + 5, x0 + w - 6, 12 - depth * 2):
            if rnd.random() < 0.11 - depth * 0.03:
                c = rnd.choice([(255, 200, 120), (120, 220, 255), (255, 120, 220)])
                d.rectangle([wx, wy, wx + 3 + depth, wy + 4 + depth], fill=lerp(base_col, c, 0.55 + 0.2 * depth))
    # vertical neon sign on some towers
    if rnd.random() < 0.28 + 0.12 * depth and not (x0 < W * 0.32 and top < H * 0.3) and not (W * 0.55 < x0 < W * 0.85 and depth < 2):
        c = rnd.choice(NEON)
        sx = x0 + rnd.randint(4, max(5, w - 30))
        sy = top + rnd.randint(20, 120)
        sh = rnd.randint(110, 260) * (depth + 2) // 3
        sw = 16 + depth * 10
        if W * 0.58 < sx + sw and sx < W * 0.84 and sy < H * 0.42:
            return  # keep the holo-billboard clear
        gd.rectangle([sx, sy, sx + sw, sy + sh], outline=rgba(c, 255), width=3)
        for k in range(sy + 10, sy + sh - 10, 22):  # abstract glyph bars
            gd.rectangle([sx + 5, k, sx + sw - 5, k + 9 + rnd.randint(0, 6)], fill=rgba(c, 230))
    # rooftop beacon
    if rnd.random() < 0.4:
        gd.ellipse([x0 + w // 2 - 3, top - 8, x0 + w // 2 + 3, top - 2], fill=rgba((255, 40, 60), 255))


# far, mid, near layers
for depth, (col, hmin, hmax, wmin, wmax) in enumerate([((18, 12, 34), int(H * .25), int(H * .60), 60, 140),
                                                      ((11, 8, 22), int(H * .10), int(H * .45), 90, 200),
                                                      ((5, 4, 10), -int(H * .05), int(H * .30), 180, 320)]):
    x = -rnd.randint(0, 80)
    while x < W:
        w = rnd.randint(wmin, wmax)
        if depth == 2 and W * 0.30 < x + w / 2 < W * 0.70:
            x += w // 2  # open street in the middle for the near layer
            continue
        tower(x, w, rnd.randint(hmin, hmax), col, depth)
        x += w + rnd.randint(4, 30)

# big horizontal holo-billboard
bx, by, bw, bh = int(W * .60), int(H * .30), int(W * .22), int(H * .10)
gd.rectangle([bx, by, bx + bw, by + bh], outline=rgba((0, 229, 255), 255), width=4)
fb = ImageFont.truetype(FONT, int(bh * 0.55))
gd.text((bx + 18, by + bh * 0.18), "BAIKAL", font=fb, fill=rgba((0, 229, 255), 255))

# street, wet floor
d.rectangle([0, GROUND, W, H], fill=(6, 4, 12))
# reflections of the glow layer, flipped and smeared
refl = glow.crop((0, GROUND - (H - GROUND), W, GROUND)).transpose(Image.FLIP_TOP_BOTTOM)
refl = refl.resize((W, H - GROUND)).filter(ImageFilter.BoxBlur(3)).resize((W, (H - GROUND) // 6)).resize((W, H - GROUND))
r_alpha = refl.split()[3].point(lambda v: int(v * 0.45))
refl.putalpha(r_alpha)
img.paste(refl, (0, GROUND), refl)

# bloom: blurred glow added, then the sharp glow on top
bloom = glow.filter(ImageFilter.GaussianBlur(18))
img.paste(bloom, (0, 0), bloom)
img.paste(bloom, (0, 0), bloom)
img.paste(glow, (0, 0), glow)

# low fog band
fog = Image.new("RGBA", (W, H), (0, 0, 0, 0))
fd = ImageDraw.Draw(fog)
for y in range(int(H * .55), GROUND + 40):
    a = int(70 * (1 - abs(y - GROUND * 0.95) / (H * 0.3)))
    if a > 0:
        fd.line([(0, y), (W, y)], fill=(160, 60, 170, a))
img.paste(fog.filter(ImageFilter.GaussianBlur(25)), (0, 0), fog.filter(ImageFilter.GaussianBlur(25)))

# rain
rain = Image.new("RGBA", (W, H), (0, 0, 0, 0))
rd = ImageDraw.Draw(rain)
for _ in range(2600):
    x, y, ln = rnd.randrange(W + 200), rnd.randrange(H), rnd.randint(14, 42)
    rd.line([(x, y), (x - ln * 0.25, y + ln)], fill=(190, 210, 255, rnd.randint(25, 80)), width=1)
img.paste(rain, (0, 0), rain)

# title, lower left
f1, f2 = ImageFont.truetype(FONT, int(H * 0.058)), ImageFont.truetype(MONO, int(H * 0.019))
t = Image.new("RGBA", (W, H), (0, 0, 0, 0))
td = ImageDraw.Draw(t)
tx, ty = int(W * 0.04), int(H * 0.06)
td.text((tx + 3, ty + 2), "PS4 // BAIKAL", font=f1, fill=(255, 43, 214, 255))
td.text((tx, ty), "PS4 // BAIKAL", font=f1, fill=(0, 229, 255, 255))
td.text((tx + 4, ty + int(H * 0.075)), "linux 7.0 · gladius neo · 36 CU", font=f2, fill=(220, 205, 255, 255))
img.paste(t.filter(ImageFilter.GaussianBlur(10)), (0, 0), t.filter(ImageFilter.GaussianBlur(10)))
img.paste(t, (0, 0), t)

# vignette
vig = Image.new("L", (W, H), 0)
ImageDraw.Draw(vig).ellipse([-W * 0.25, -H * 0.35, W * 1.25, H * 1.35], fill=255)
vig = vig.filter(ImageFilter.GaussianBlur(160))
img = ImageChops.multiply(img, Image.merge("RGB", (vig, vig, vig)).point(lambda v: 70 + v * 185 // 255))
img.save(OUT, optimize=True)
print(OUT, W, H)
