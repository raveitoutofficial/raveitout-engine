# Renders the carousel centre glow and its flash as PNGs with see-through
# centres, into Themes/RaveItOut/BGAnimations/ScreenSelectMusic overlay/:
#   carousel_glow.png   steady glow: soft rose pink, purple haze, faint cyan edge
#   carousel_flash.png  white rim + pink bloom, drawn additively for the pop-in
# The glow is clamped to MX units left/right and MY units above/below the
# square, so it never reaches the title bar above or the info band below.
# The Lua side zooms each image to (square + 2*MX) x (square + 2*MY).
# Usage: python3 make_carousel_glow.py <overlay folder>
import sys, os
from PIL import Image, ImageDraw, ImageFilter, ImageChops
SQ, MX, MY, SCALE = 200, 40, 17, 3
W, H = (SQ + 2 * MX) * SCALE, (SQ + 2 * MY) * SCALE
x0, y0 = MX * SCALE, MY * SCALE
x1, y1 = x0 + SQ * SCALE, y0 + SQ * SCALE

def smooth(t):
    t = max(0.0, min(1.0, t)); return t * t * (3 - 2 * t)

# 1 over the square's rows/columns, falling to 0 at the image edge
fx = [smooth(min(x - 0, W - 1 - x) / float(x0)) if (x < x0 or x >= x1) else 1.0 for x in range(W)]
fy = [smooth(min(y - 0, H - 1 - y) / float(y0)) if (y < y0 or y >= y1) else 1.0 for y in range(H)]
clamp = Image.new("L", (W, H))
clamp.putdata([int(255 * fx[x] * fy[y]) for y in range(H) for x in range(W)])
hole = Image.new("L", (W, H), 255)
ImageDraw.Draw(hole).rectangle((x0, y0, x1 - 1, y1 - 1), fill=0)

def render(layers):
    out = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    for color, spread, blur, alpha in layers:
        s, b = spread * SCALE, blur * SCALE
        m = Image.new("L", (W, H), 0)
        ImageDraw.Draw(m).rounded_rectangle((x0 - s, y0 - s, x1 + s, y1 + s),
                                            radius=int((4 + spread) * SCALE), fill=int(255 * alpha))
        m = m.filter(ImageFilter.GaussianBlur(b))
        m = ImageChops.multiply(ImageChops.multiply(m, hole), clamp)
        layer = Image.new("RGBA", (W, H), color + (0,))
        layer.putalpha(m)
        out = Image.alpha_composite(out, layer)
    return out

dest = sys.argv[1] if len(sys.argv) > 1 else "."
# (colour, spread, blur, strength) in units
render([((140, 60, 255), 6, 14, 0.6),       # purple haze
        ((255, 110, 180), 2, 5, 0.9),       # soft rose pink
        ((90, 220, 255), 0, 1.5, 0.5)]      # faint cyan edge
       ).save(os.path.join(dest, "carousel_glow.png"))
render([((255, 170, 220), 6, 10, 1.0),      # pink bloom
        ((255, 255, 255), 1, 2.5, 1.0)]     # white rim
       ).save(os.path.join(dest, "carousel_flash.png"))
print(W, "x", H, "px for", SQ + 2 * MX, "x", SQ + 2 * MY, "units")
