#!/usr/bin/env python3
"""Makes a host's shared font stand-ins (dm/font) from open fonts, so a host can be published: nxnative's
make_shared_fonts.py cuts them from macOS's Arial Unicode and Arial Rounded Bold, which may not be passed on.
Types 0-4 are cut, as make_shared_fonts.py cuts them (no hinting, the characters of each type only), from Noto Sans
JP, SC, TC and KR, and the button icons' letters (make_ext_font.py) come from Nunito Black. All of them are under the
SIL Open Font License 1.1, whose text goes into the folder with them (OFL.txt). The fonts are downloaded from
google/fonts at a fixed commit and checked against their SHA-256.
Usage: open_fonts.py <out dir> [<download cache dir>]; needs fontTools"""
import hashlib, os, sys, tempfile, urllib.request

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
sys.path.insert(0, os.path.join(ROOT, 'dm', 'tools'))
import make_ext_font, make_shared_fonts  # noqa: E402
from fontTools.ttLib import TTFont  # noqa: E402
from fontTools.varLib import instancer  # noqa: E402

COMMIT = '1179807583d55291a13604e30b6affd988d08bb4'
FONTS = {   # name: (path in google/fonts, SHA-256, weight)
    'NotoSansJP': ('ofl/notosansjp/NotoSansJP%5Bwght%5D.ttf', 'c2f3b4d463500a2ddcd3849cded1fceeb9fd6d1c32e6cbecd568453ba50fc68f', 400),
    'NotoSansSC': ('ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf', 'a3041811a78c361b1de50f953c805e0244951c21c5bd412f7232ef0d899af0da', 400),
    'NotoSansTC': ('ofl/notosanstc/NotoSansTC%5Bwght%5D.ttf', '864727d210d54f2537bbe23b3a839436c3992af72de9322af5270897246bd44f', 400),
    'NotoSansKR': ('ofl/notosanskr/NotoSansKR%5Bwght%5D.ttf', '194018e6b2b293a7964f037b25c0249ce1418bc9ab3c971060a03aa57861e252', 400),
    'Nunito': ('ofl/nunito/Nunito%5Bwght%5D.ttf', 'bb55a5ca5c2042335b3991af27c4d0705d0ef41cac6164ac737fd8f2a1e85207', 900),
}
SOURCE = {0: 'NotoSansJP', 1: 'NotoSansSC', 2: 'NotoSansSC', 3: 'NotoSansTC', 4: 'NotoSansKR'}   # make_shared_fonts.TYPES
LICENCES = ['ofl/notosansjp/OFL.txt', 'ofl/nunito/OFL.txt']


def fetch(path, cache):
    out = os.path.join(cache, path.replace('/', '_').replace('%5B', '[').replace('%5D', ']'))
    if not os.path.exists(out):
        with urllib.request.urlopen(f'https://raw.githubusercontent.com/google/fonts/{COMMIT}/{path}', timeout=120) as r:
            data = r.read()
        with open(out + '.part', 'wb') as f:
            f.write(data)
        os.replace(out + '.part', out)
    return out


def static(name, cache):
    """The font at its weight, without the variation tables (the console's font engine reads static TrueType)."""
    path, sha, weight = FONTS[name]
    out = os.path.join(cache, f'{name}-{weight}.ttf')
    if not os.path.exists(out):
        src = fetch(path, cache)
        with open(src, 'rb') as f:
            got = hashlib.sha256(f.read()).hexdigest()
        if got != sha:
            os.remove(src)
            sys.exit(f'{name}: SHA-256 {got}, expected {sha}')
        instancer.instantiateVariableFont(TTFont(src), {'wght': weight}).save(out)
    return out


def build(out_dir, cache):
    os.makedirs(out_dir, exist_ok=True)
    os.makedirs(cache, exist_ok=True)
    sets = make_shared_fonts.charsets()
    for t, fn, name in make_shared_fonts.TYPES:
        chars, glyphs = make_shared_fonts.cut(static(SOURCE[t], cache), os.path.join(out_dir, fn), sets[t], name)
        print('%s: type %d from %s, %d characters, %d glyphs' % (fn, t, SOURCE[t], chars, glyphs))
    make_ext_font.build(os.path.join(out_dir, make_shared_fonts.EXT), static('Nunito', cache))
    with open(os.path.join(out_dir, 'OFL.txt'), 'w', encoding='utf-8') as f:
        f.write('The fonts in this folder are cut from Noto Sans JP, SC, TC and KR and from Nunito (google/fonts '
                f'{COMMIT[:12]}), renamed and changed as the SIL Open Font License 1.1 allows.\n')
        for path in LICENCES:
            with open(fetch(path, cache), encoding='utf-8') as lic:
                f.write('\n' + '-' * 72 + '\n' + lic.read())


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    build(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else os.path.join(tempfile.gettempdir(), 'ounce-open-fonts'))
