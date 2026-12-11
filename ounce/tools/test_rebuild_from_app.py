#!/usr/bin/env python3
"""Checks that the engine's pack_dump.py still takes a game built again from its installed app (ounce_build.py
rebuild_from_app): a version folder with exefs/, the app's romfs.img, its aoc/ and jit/ (links), as OunceSources makes it.
Run it after every nxnative or NX2Apple update. The program ID is faked (no game files are needed).
Usage: ounce/tools/test_rebuild_from_app.py <engine dir (ounce/tools/engine.sh's output)>"""
import importlib.util, os, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
E = Path(sys.argv[1]).resolve()
sys.path[:0] = [str(E / 'scripts'), str(E / 'dm/tools'), str(ROOT / 'ounce/python/app'), str(ROOT / 'ounce/bridge/python')]
import pack_dump as pd  # noqa: E402

pd.program_id = lambda p: 0x0100000000010000
spec = importlib.util.spec_from_file_location('ounce_build', ROOT / 'ounce/python/app/ounce_build.py')
ob = importlib.util.module_from_spec(spec); spec.loader.exec_module(ob)
ob.rebuild_from_app(pd)
assert pd.pack_version.__module__ == 'ounce_build', 'rebuild_from_app did not take over pack_dump.py (see its [RED] line)'

with tempfile.TemporaryDirectory() as t:
    t = Path(t); app = t / 'app'
    for d in ('ounce-source/exefs', 'aoc', 'jit'): (app / d).mkdir(parents=True)
    for f, text in (('ounce-source/exefs/main', 'code'), ('ounce-source/exefs/main.npdm', 'npdm'), ('ounce-source/control.nacp', 'nacp'),
                    ('romfs.img', 'IMG'), ('aoc/1.img', 'DLC'), ('jit/jit.img', 'JIT')):
        (app / f).write_text(text)
    for ver, v in ((458752, t / 'dump/updates/458752'), (0, t / 'base')):
        v.mkdir(parents=True)
        for n, target in (('exefs', 'ounce-source/exefs'), ('romfs.img', 'romfs.img'), ('control.nacp', 'ounce-source/control.nacp'), ('aoc', 'aoc'), ('jit', 'jit')):
            os.symlink(app / target, v / n)
        dump = t / 'dump' if ver else v
        assert pd.is_dump(dump), f'not a dump: {dump}'
        pid, vers, dlc = pd.scan(dump)
        src = vers[ver] if ver else pd.base_of(dump)
        work = t / f'work{ver}'; out = work / f'extract/v{ver}'
        pd.pack_version(src, pid, out, say=lambda s: None)
        pd.pack_dlc(pid, dlc, work / 'aoc', say=lambda s: None)
        assert (out / 'RomFS.img').read_text() == 'IMG' and not (out / 'RomFS.img').is_symlink()
        assert (out / 'ExeFS/main').read_text() == 'code' and (out / 'control.nacp').read_text() == 'nacp'
        assert (out / 'jit/jit.img').read_text() == 'JIT' and (work / 'aoc/1.img').read_text() == 'DLC'
print('OK: a game is built again from its installed app with this engine')
