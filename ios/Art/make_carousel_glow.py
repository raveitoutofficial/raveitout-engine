# Renders the carousel centre glow ("B": pink glow, purple haze, faint cyan
# edge) as a PNG with a see-through centre, for
# Themes/RaveItOut/BGAnimations/ScreenSelectMusic overlay/carousel_glow.png.
# The square is SQ units; the image is drawn at SCALE px per unit with MARGIN
# units of glow room on every side. Usage: python3 make_carousel_glow.py <out.png>
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageChops
SQ, MARGIN, SCALE = 210, 60, 2
N = (SQ + 2 * MARGIN) * SCALE
x0 = y0 = MARGIN * SCALE
x1 = y1 = (MARGIN + SQ) * SCALE
out = Image.new("RGBA", (N, N), (0, 0, 0, 0))
hole = Image.new("L", (N, N), 255)
ImageDraw.Draw(hole).rectangle((x0, y0, x1 - 1, y1 - 1), fill=0)
# (colour, spread, blur, strength) in units, same as the approved mock-up
for color, spread, blur, alpha in [((140, 60, 255), 20, 28, 0.65), ((255, 46, 147), 4, 9, 0.9), ((90, 220, 255), 0, 2, 0.6)]:
    s, b = spread * SCALE, blur * SCALE
    m = Image.new("L", (N, N), 0)
    ImageDraw.Draw(m).rounded_rectangle((x0 - s, y0 - s, x1 + s, y1 + s), radius=(8 + spread) * SCALE, fill=int(255 * alpha))
    m = ImageChops.multiply(m.filter(ImageFilter.GaussianBlur(b)), hole)
    layer = Image.new("RGBA", (N, N), color + (0,))
    layer.putalpha(m)
    out = Image.alpha_composite(out, layer)
out.save(sys.argv[1] if len(sys.argv) > 1 else "carousel_glow.png")
print(N, "px for", SQ + 2 * MARGIN, "units")
