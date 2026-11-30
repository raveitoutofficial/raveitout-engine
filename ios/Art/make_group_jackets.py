# Placeholder folder jackets for the song select carousel: one square jacket
# per song group (same look as the placeholder group banners: diagonal stripes
# in the group's two colours, a dark band with the name), plus a blank one the
# theme writes any other folder's name on, and a band-less one the theme
# puts the RIO sort art on (levels, letters, BPM, years, sort choices).
# Output: Themes/RaveItOut/Graphics/GroupJackets/*.png (512x512).
# Usage: python3 make_group_jackets.py <GroupJackets folder>
import sys, os
from PIL import Image, ImageDraw, ImageFont, ImageFilter
N = 512
FONT = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"
GROUPS = [  # file, name on the jacket, top colour, bottom colour
    ("worldwide", "THE WORLDWIDE RAVE", (43, 55, 168), (94, 35, 161)),
    ("season2", "SEASON 2", (207, 60, 154), (111, 45, 154)),
    ("miami", "MIAMI NIGHTS", (203, 81, 160), (56, 152, 186)),
    ("wip", "WORK IN PROGRESS", (231, 121, 40), (199, 54, 56)),
    ("mixtapes", "MIXTAPES", (227, 162, 33), (211, 108, 40)),
    ("easy", "EASY", (38, 170, 116), (26, 148, 158)),
    ("generic", "", (70, 78, 120), (40, 40, 72)),
    ("sortbg", None, (70, 78, 120), (40, 40, 72)),  # no band: the theme puts the RIO sort art on it
]

def jacket(name, c0, c1):
    im = Image.new("RGB", (N, N))
    px = im.load()
    for y in range(N):
        t = y / (N - 1)
        row = tuple(int(c0[i] + (c1[i] - c0[i]) * t) for i in range(3))
        for x in range(N):
            px[x, y] = row
    d = ImageDraw.Draw(im, "RGBA")
    for k in range(-N, 2 * N, 46):          # diagonal stripes
        d.line((k, N, k + N, 0), fill=(255, 255, 255, 70), width=5)
    # soft vignette so the band and edges read well next to real jackets
    v = Image.new("L", (N, N), 0)
    ImageDraw.Draw(v).rectangle((40, 40, N - 40, N - 40), fill=255)
    v = v.filter(ImageFilter.GaussianBlur(60))
    im = Image.composite(im, Image.new("RGB", (N, N), tuple(c // 2 for c in c1)), v)
    d = ImageDraw.Draw(im, "RGBA")
    if name is None:
        d.rectangle((4, 4, N - 5, N - 5), outline=(255, 255, 255, 120), width=4)
        return im
    bt, bb = 180, 332                        # dark band
    d.rectangle((0, bt, N, bb), fill=(14, 13, 32, 235))
    d.line((0, bt, N, bt), fill=(255, 255, 255, 200), width=3)
    d.line((0, bb, N, bb), fill=(255, 255, 255, 200), width=3)
    small = ImageFont.truetype(FONT, 30)
    d.text((N / 2, bt + 30), "RAVE IT OUT", font=small, fill=(255, 255, 255), anchor="mm")
    if name:
        size = 76
        while True:
            big = ImageFont.truetype(FONT, size)
            if d.textlength(name, font=big) <= N - 50 or size <= 30:
                break
            size -= 2
        d.text((N / 2, bt + 92), name, font=big, fill=(255, 255, 255), anchor="mm")
    d.rectangle((4, 4, N - 5, N - 5), outline=(255, 255, 255, 120), width=4)
    return im

dest = sys.argv[1] if len(sys.argv) > 1 else "."
for f, name, c0, c1 in GROUPS:
    jacket(name, c0, c1).save(os.path.join(dest, f + ".png"))
print("ok")
