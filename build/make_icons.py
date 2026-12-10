"""Makes BeamDisc's app icons from the two logo images in client/assets/brand:
logo.png (the full-colour logo) and android_logo.png (the flat one Android's
launcher uses). Run again after changing either:  python build/make_icons.py

  client/assets/brand/logo_512.png          the logo inside the app
  client/windows/runner/resources/app_icon.ico
  client/linux/beamdisc.png                 the Linux menu icon (install.sh)
  client/android/app/src/main/res/          launcher icons, adaptive and plain
"""
import os
from PIL import Image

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
    # The plain icon, for launchers that don't take adaptive ones.
    save(sized(flat, round(48 * k)), RES, f'mipmap-{name}', 'ic_launcher.png')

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
