"""Makes BeamDisc's app icons from the two logo images in client/assets/brand:
logo.png (the full-colour logo) and android_logo.png (the flat one Android's
launcher uses), and for the TV banner lettering.png, the name as written in
"beamdisc banner for github.psd". Run again after changing one:
python build/make_icons.py

  client/assets/brand/logo_512.png          the logo inside the app
  client/assets/brand/logo_marks.png        the flat one's marks, for the loading sign
  client/assets/brand/logo_sheen.png        the disc's colours, which turn under them
  client/windows/runner/resources/app_icon.ico
  client/linux/beamdisc.png                 the Linux menu icon (install.sh)
  client/android/app/src/main/res/          launcher icons, adaptive and plain,
                                            and the banner on a TV's home screen
"""
import math
import os
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CLIENT = os.path.join(ROOT, 'client')
BRAND = os.path.join(CLIENT, 'assets', 'brand')
RES = os.path.join(CLIENT, 'android', 'app', 'src', 'main', 'res')

logo = Image.open(os.path.join(BRAND, 'logo.png')).convert('RGBA')
flat = Image.open(os.path.join(BRAND, 'android_logo.png')).convert('RGBA')


def sized(im, px):
    return im.resize((px, px), Image.LANCZOS)


def save(im, *path):
    p = os.path.join(*path)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    im.save(p, optimize=True)


save(sized(logo, 512), BRAND, 'logo_512.png')
save(sized(logo, 256), CLIENT, 'linux', 'beamdisc.png')
sized(logo, 256).save(os.path.join(CLIENT, 'windows', 'runner', 'resources', 'app_icon.ico'),
                      sizes=[(16, 16), (20, 20), (24, 24), (32, 32), (40, 40), (48, 48), (64, 64), (128, 128), (256, 256)])

# Android. The flat logo is a grey disc: the adaptive icon's background is
# that grey, and its foreground is the logo sized so that the play mark and
# letters sit inside the 66 dp the launcher always shows, whatever shape it
# cuts the icon to.
def white_marks(im):
    """Only the logo's white marks, as white on transparent."""
    lum = im.convert('L').point(lambda v: 0 if v < 160 else min(255, (v - 160) * 255 // 80))
    out = Image.new('RGBA', im.size, (255, 255, 255, 0))
    out.putalpha(Image.composite(lum, Image.new('L', im.size, 0), im.getchannel('A')))
    return out


grey = flat.getpixel((flat.width // 2, flat.height // 10))[:3]


def marks(im):
    """The play mark, the letters and their shadow without the grey disc: over
    that grey they look as they did, and over other colours they fit in."""
    g = grey[0]
    lum = im.convert('L')
    light = lum.point(lambda v: max(0, (v - g) * 255 // (255 - g)))
    alpha = lum.point(lambda v: (v - g) * 255 // (255 - g) if v > g + 2 else (g - v) * 255 // g if v < g - 2 else 0)
    # Not the disc's edge.
    inside = Image.new('L', im.size, 0)
    e = im.width // 40
    ImageDraw.Draw(inside).ellipse((e, e, im.width - e, im.height - e), fill=255)
    out = Image.merge('RGBA', [light.point(lambda v: 255 if v else 0)] * 3 + [alpha])
    out.putalpha(Image.composite(alpha, Image.new('L', im.size, 0), inside))
    return out


save(sized(marks(flat), 384), BRAND, 'logo_marks.png')


def sheen(px):
    """The full-colour logo's colours as a disc shows them: two opposite fans
    of light, see-through between them. A picture rather than a gradient drawn
    by the app: some Android graphics drivers leave that one out."""
    fan = [(0, (227, 160, 220, 0)), (.06, (227, 160, 220, 230)), (.12, (69, 90, 168, 230)), (.18, (58, 147, 168, 230)),
           (.25, (200, 216, 168, 230)), (.33, (200, 216, 168, 0)), (.5, (227, 160, 220, 0))]
    out = Image.new('RGBA', (px, px), (0, 0, 0, 0))
    dots, c = out.load(), (px - 1) / 2
    for y in range(px):
        for x in range(px):
            if math.hypot(x - c, y - c) > px * .4925:
                continue
            a = math.atan2(y - c, x - c) / (2 * math.pi) % .5
            for (f, p), (t, q) in zip(fan, fan[1:]):
                if a <= t:
                    k = (a - f) / (t - f)
                    dots[x, y] = tuple(round(i + (j - i) * k) for i, j in zip(p, q))
                    break
    return out


save(sized(sheen(768), 384), BRAND, 'logo_sheen.png')
# The logo with its disc's soft edge (light-fringed in the source) made
# plain grey, for laying on the grey background.
solid = flat.copy()
edge = solid.getchannel('A').point(lambda v: 255 if 0 < v < 255 else 0)
solid.paste(Image.new('RGBA', solid.size, grey + (255,)), (0, 0), edge)
# On a grey square before scaling, so the scaling leaves no seam either.
solid = Image.alpha_composite(Image.new('RGBA', solid.size, grey + (255,)), solid)
densities = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
for name, k in densities.items():
    layer = round(108 * k)
    # Filled with the grey too, so the disc's edge doesn't show as a ring.
    fg = Image.new('RGBA', (layer, layer), grey + (255,))
    disc = sized(flat, round(64 * k))
    off = (layer - disc.width) // 2
    fg.alpha_composite(sized(solid, round(64 * k)), (off, off))
    save(fg, RES, f'mipmap-{name}', 'ic_launcher_foreground.png')
    # Themed icons (Android 13+) take only the shape: the white play mark
    # and letters, without the disc or their shadow.
    mono = Image.new('RGBA', (layer, layer), (0, 0, 0, 0))
    mono.alpha_composite(white_marks(disc), (off, off))
    save(mono, RES, f'mipmap-{name}', 'ic_launcher_monochrome.png')
    # The plain icon, for launchers that don't take adaptive ones: 80 dp, the
    # size TVs ask for.
    save(sized(flat, round(80 * k)), RES, f'mipmap-{name}', 'ic_launcher.png')


def tv_banner():
    """The logo and the name over a grey gradient, at twice the largest size."""
    w, h = 1280, 720
    light, dark = (176, 176, 178), (44, 44, 47)
    slope = Image.new('L', (w, h))
    slope.putdata([round(255 * (x * w + y * h) / (w * w + h * h)) for y in range(h) for x in range(w)])
    out = Image.merge('RGB', [slope.point(lambda v, a=a, b=b: round(a + (b - a) * v / 255))
                              for a, b in zip(light, dark)]).convert('RGBA')

    def lay(im, x, off, blur, strength):
        y = (h - im.height) // 2
        shade = Image.new('L', (w, h))
        shade.paste(im.getchannel('A'), (x + off, y + off))
        shade = shade.filter(ImageFilter.GaussianBlur(blur)).point(lambda v: round(v * strength))
        black = Image.new('RGBA', (w, h), (0, 0, 0, 0))
        black.putalpha(shade)
        out.alpha_composite(black)
        out.alpha_composite(im, (x, y))

    name = Image.open(os.path.join(BRAND, 'lettering.png')).convert('RGBA')
    name = name.resize((round(name.width * 330 / name.height), 330), Image.LANCZOS)
    disc, gap = sized(logo, 420), 64
    x = (w - disc.width - gap - name.width) // 2
    lay(disc, x, 8, 14, .5)
    lay(name, x + disc.width + gap, 7, 7, .55)
    return out.convert('RGB')


banner = tv_banner()
for name, k in densities.items():
    save(banner.resize((round(160 * k), round(90 * k)), Image.LANCZOS), RES, f'mipmap-{name}', 'banner.png')

os.makedirs(os.path.join(RES, 'mipmap-anydpi-v26'), exist_ok=True)
adaptive = '''<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
    <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/>
</adaptive-icon>
'''
with open(os.path.join(RES, 'mipmap-anydpi-v26', 'ic_launcher.xml'), 'w', newline='\n') as f:
    f.write(adaptive)
with open(os.path.join(RES, 'values', 'ic_launcher_background.xml'), 'w', newline='\n') as f:
    f.write('<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
            f'    <color name="ic_launcher_background">#{grey[0]:02X}{grey[1]:02X}{grey[2]:02X}</color>\n'
            '</resources>\n')
print('icons made; launcher background', grey)
