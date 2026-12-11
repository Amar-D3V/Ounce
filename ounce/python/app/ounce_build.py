"""Builds a game's IPA on the iPhone with nxnative's own build script (scripts/build_ipa_from_nsp.py), in the Ounce app.

Usage: ounce_build <the arguments of build_ipa_from_nsp.py>   (python -m ounce_build ... on a Mac, with OUNCE_ON_IOS=1)

nxnative's script runs unchanged; what an iOS app lacks is supplied around it:
- every command it starts goes to the tool bridge (sitecustomize.py, ounce_bridge.py): Xcode's tools, nx_extract,
  dmsh_xlate and spirv-cross in-process, Python scripts in this interpreter (ounce_inprocess.py), and its app build,
  dm/ios/tools/build_ipa.sh, to ounce_ipa.py, which finishes a prebuilt host instead of compiling one;
- the checks for tools only a Mac has (Xcode, xcodegen, make, zstd, glslang) are left out, and so is the Rosetta check;
- a RomFS image whose file identity changes while its file formats are checked is checked again (twice at most), with
  what changed in the log: on the iPhone the image the extraction has just finished has changed under that check;
- the rewrite (patch_nso.py, one module after another) reports how far it is only when a module is done, and main is
  most of the work: its progress is estimated from the modules' sizes and this iPhone's rate, learnt from the last
  rewrites (rewrite_rate.json in Application Support/Ounce), so the bar moves while main is rewritten;
- a game that compiles shaders at run time (glslcCompile) is not booted in the Mac host to capture them: the game
  itself saves them on the iPhone (DM_GLSLC_CAPTURE=glslc_capture in its bundled env.txt, a folder in its Documents),
  and the next build of the game takes them from its LiveContainer data folder; the first build has none of them;
- the 5 GB the script wants free in the IPA's folder before its app build are not asked for: ounce_ipa.py writes no IPA
  and makes the app from clones of the build's files, which take no space (OUNCE_APP_OUT);
- the environment holds what those tools would answer (the iOS SDK's version for xcrun) and keeps the work in this
  process (DMSH_PROCS=0: shader workers as threads; DM_REWRITE_J=1: the rewriter's scans in this thread);
  DM_ALLOW_OTHER_METAL=1, since the Metal compiler is the device's own (ounce/runtime compiles the shader sources).
OUNCE_NXNATIVE names the nxnative tree to run (a writable copy: the build writes into it). In the app it is unset and
the bundle's tree (OUNCE_NXNATIVE_BUNDLE, read-only) is copied to Application Support once per app build, with the Mac
tools nxnative fingerprints by their bytes unpacked into it (install_in_app.sh packs them as nxnative-tools/*.gz);
without either, the tree that holds the scripts/ this module finds on sys.path.
"""
import gzip, os, shutil, sys, time
from pathlib import Path

IOS_SDK_VERSION = '26.0'   # nxnative's iOS deployment target (dm/ios/project.yml): what xcrun --show-sdk-version answers


def working_copy(bundle):
    """The writable copy of the bundle's nxnative tree, made again when the app carries another one"""
    base = Path(os.environ.get('OUNCE_APP_SUPPORT') or Path.home() / 'Library/Application Support') / 'nxnative'
    stamp = (bundle / '.ounce-stamp').read_text().strip() if (bundle / '.ounce-stamp').is_file() else ''
    if stamp and (base / '.ounce-stamp').is_file() and (base / '.ounce-stamp').read_text().strip() == stamp:
        return base
    print(f'nxnative: copying the app\'s scripts to {base}', flush=True)
    tmp = base.with_name('nxnative.new')
    shutil.rmtree(tmp, ignore_errors=True)
    shutil.copytree(bundle, tmp, ignore=shutil.ignore_patterns('.ounce-stamp'))
    tools = bundle.parent / 'nxnative-tools'
    for gz in tools.rglob('*.gz') if tools.is_dir() else ():
        dst = tmp / gz.relative_to(tools).with_suffix('')
        dst.parent.mkdir(parents=True, exist_ok=True)
        with gzip.open(gz) as i, open(dst, 'wb') as o: shutil.copyfileobj(i, o)
        dst.chmod(0o755)
    (tmp / '.ounce-stamp').write_text(stamp + '\n')   # last: a copy that was cut short is made again
    shutil.rmtree(base, ignore_errors=True)
    tmp.rename(base)
    return base


def nxnative_root():
    r = os.environ.get('OUNCE_NXNATIVE')
    if r: return Path(r)
    b = os.environ.get('OUNCE_NXNATIVE_BUNDLE')
    if b and Path(b).is_dir():
        root = working_copy(Path(b))
        os.environ['OUNCE_NXNATIVE'] = str(root)
        return root
    for p in sys.path:
        if p and (Path(p) / 'scripts/build_ipa_from_nsp.py').is_file(): return Path(p)
    sys.exit('[RED] OUNCE_NXNATIVE is not set (the nxnative tree to build with)')


def environment():
    for k, v in {'DMSH_PROCS': '0', 'DM_REWRITE_J': '1', 'DM_ALLOW_OTHER_METAL': '1',
                 'OUNCE_SDK_IPHONEOS_VERSION': IOS_SDK_VERSION, 'OUNCE_SDK_IPHONEOS_BUILD_VERSION': 'ounce',
                 'OUNCE_SDK_IPHONEOS_PATH': '/ounce/sdk/iphoneos', 'OUNCE_SDK_MACOSX_VERSION': IOS_SDK_VERSION,
                 'OUNCE_SDK_MACOSX_PATH': '/ounce/sdk/macosx', 'OUNCE_SDK_MACOSX_BUILD_VERSION': 'ounce'}.items():
        os.environ.setdefault(k, v)


def rebuild_from_app(pd):
    """A game built again from its installed app, without its packages (ounce/home/OunceRefresh.swift, OunceSources): a dump
    folder whose version holds exefs/ (the game's own code, which ounce_ipa.py keeps in the app as ounce-source/), the app's
    romfs.img in place of a romfs/ folder, and the app's aoc/ (its DLC images) beside it. pack_dump.py takes only a
    romfs/ folder: these let it take the image as it is (an APFS clone, no space) and keep the DLC images."""
    need = ('is_version', 'is_dump', 'pack_version', 'pack_dlc', 'has_code', 'base_of', 'updates', 'program_id', 'Error',
            '_remove_entry', 'exefs', 'clone', 'copy_control')
    if missing := [n for n in need if not hasattr(pd, n)]:   # a newer pack_dump.py: no rebuild from an app, a picked game still builds
        print(f'[RED] ounce: pack_dump.py lacks {", ".join(missing)}: a game cannot be built again from its installed app', flush=True)
        return
    img = lambda src: (src / 'romfs.img').is_file() and not (src / 'romfs').is_dir()
    real_is_version, real_is_dump, real_pack_version, real_pack_dlc = pd.is_version, pd.is_dump, pd.pack_version, pd.pack_dlc
    kept = {}

    def is_version(src): return real_is_version(src) or (pd.has_code(src) and img(src))

    def is_dump(folder):
        if real_is_dump(folder): return True
        base = pd.base_of(folder)
        return bool(base and img(base)) or any(is_version(p) for p in pd.updates(folder).values())

    def pack_version(src, app, out, say=print):
        if not img(src): return real_pack_version(src, app, out, say)
        if (pid := pd.program_id(src / 'exefs/main.npdm')) != app: raise pd.Error(f'{src}: program ID {pid:016X}, the base is {app:016X}')
        pd._remove_entry(out / 'extract.key')
        pd.exefs(src / 'exefs', out / 'ExeFS')
        pd.copy_control(src, out)
        out.mkdir(parents=True, exist_ok=True)
        pd._remove_entry(out / 'RomFS.img')
        say(f'the installed game\'s files: {src / "romfs.img"} → {out / "RomFS.img"}')
        pd.clone((src / 'romfs.img').resolve(), out / 'RomFS.img')
        for name in ('html', 'html.key', 'romfs_programs', 'jit'):   # the app's offline pages, other programs' RomFS and JIT image, as the extraction leaves them
            pd._remove_entry(out / name)
            if (src / name).exists(): shutil.copytree((src / name).resolve(), out / name, copy_function=lambda a, b: pd.clone(a, b))
        for d in (src, src.parent.parent):
            if (d / 'aoc').is_dir(): kept['aoc'] = d / 'aoc'; break

    def pack_dlc(app, dlc, aoc, say=print, *, aoc_base=None):
        if dlc or 'aoc' not in kept: return real_pack_dlc(app, dlc, aoc, say, aoc_base=aoc_base)
        aoc.mkdir(parents=True, exist_ok=True)
        for f in sorted(kept['aoc'].glob('*.img')):
            pd._remove_entry(aoc / f.name); pd.clone(f.resolve(), aoc / f.name)
            say(f'the installed game\'s DLC: {f.name}')

    pd.is_version, pd.is_dump, pd.pack_version, pd.pack_dlc = is_version, is_dump, pack_version, pack_dlc


def patch(b, argv):
    real_prereqs = b.check_prereqs

    def check_prereqs(env, xlate, mac=False):
        """nxnative's check without the Mac's tools: Python's modules, Capstone 5, the Metal compiler and the translator"""
        if mac: raise b.BuildError('a Mac build is not possible on the iPhone')
        missing = [m for m in ('lz4.block', 'capstone', 'fontTools', 'zbic') if not b._importable(m)] + ([] if b._importable('compression.zstd') or b._importable('backports.zstd') else ['backports.zstd'])
        if missing: raise b.BuildError(f'the app\'s Python is missing modules: {", ".join(missing)}')
        b.check_capstone()
        mtl = b.subprocess.run(['xcrun', '-sdk', 'iphoneos', 'metal', '--version'], capture_output=True, text=True, env=env)
        if mtl.returncode: raise b.BuildError(f'the bridge\'s Metal tool does not run: {mtl.stderr.strip()}')
        if not xlate.exists(): raise b.BuildError(f'the shader translator\'s file is missing (its fingerprint is read from it): {xlate}')
        b.check_translator(xlate, env)
    check_prereqs.__wrapped__ = real_prereqs
    b.check_prereqs = check_prereqs
    b.check_native_python = lambda: None   # Rosetta: not on an iPhone
    rebuild_from_app(b.pack_dump)

    real_free_gb = b.free_gb
    out_dir = os.environ.get('OUNCE_APP_OUT') and output_folder(argv)

    def free_gb(p):
        """The free space, except before the app build (asked of the output folder): the app is cloned, so it needs none"""
        free = real_free_gb(p)
        if out_dir and Path(p).resolve() == out_dir: return max(free, 5.0)
        return free
    b.free_gb = free_gb

    real_check_formats = b.check_formats

    def check_formats(dirs):
        """nxnative's check, again when an image changed while it was read (the change goes to the log)"""
        images = [img for d in dirs.values() for img in [Path(d) / 'RomFS.img', *sorted((Path(d) / b.pack_nup.PROGRAMS).glob('*.img'))]]
        for attempt in range(3):
            before = {img: b.romfs_image.file_identity(img) for img in images if img.is_file()}
            try: return real_check_formats(dirs)
            except b.BuildError as e:
                if 'changed while checking file formats' not in str(e) or attempt == 2: raise
                fields = ('inode', 'size', 'mtime', 'ctime')
                for img, was in before.items():
                    now = b.romfs_image.file_identity(img) if img.is_file() else None
                    if now != was:
                        diff = ', '.join(f'{f} {x} → {y}' for f, x, y in zip(fields, was, now or [None] * 4) if x != y)
                        print(f'[Ounce] {img.name} changed while checked ({diff}); checking it again', flush=True)
                time.sleep(5)
    check_formats.__wrapped__ = real_check_formats
    b.check_formats = check_formats

    real_capture = b.capture_glslc

    def capture_glslc(repo, dirs, pkg_ver, patched, work, env, logs, g):
        """The run-time shaders from the game's own run on this iPhone (no Mac host to boot it in), and the switch that
        has the game save them"""
        env_file = work / 'ounce_glslc_env.txt'
        env_file.parent.mkdir(parents=True, exist_ok=True)
        env_file.write_text('DM_GLSLC_CAPTURE=glslc_capture\n')   # relative to the game's Documents (its working directory)
        if not b.DM_ENV_FILE: b.DM_ENV_FILE = str(env_file)
        found = game_captures(g.id)
        if found:
            cap = Path(dirs[pkg_ver]) / 'glslc_capture'
            cap.mkdir(parents=True, exist_ok=True)
            for f in found: shutil.copy2(f, cap / f.name)
            print(f'[Ounce] glslc: {len(found)} run-time shaders the game saved on this iPhone', flush=True)
            return real_capture(repo, dirs, pkg_ver, patched, work, env, logs, g)
        b.PROG.stage('GLSLC capture')
        b.PROG.end('none yet: start the game once, then build it again', warn=True)
        print('[Ounce] glslc: this game compiles some shaders while it runs. They are saved when it first starts; '
              'until it is built again after that, those shaders are missing', flush=True)
        return None
    capture_glslc.__wrapped__ = real_capture
    b.capture_glslc = capture_glslc

    real_run_parallel = b.proc_group.run_parallel

    def run_parallel(items, jobs, make_cmd, log_path, *, env=None, tool='subprocess', on_done=None, poll=0.2):
        if tool != 'patch_nso.py' or on_done is None:
            return real_run_parallel(items, jobs, make_cmd, log_path, env=env, tool=tool, on_done=on_done, poll=poll)
        return estimated_rewrite(b, real_run_parallel, list(items), jobs, make_cmd, log_path, env, tool, poll)
    run_parallel.__wrapped__ = real_run_parallel
    b.proc_group.run_parallel = run_parallel


def game_captures(title_id):
    """The GLSLC outputs the installed game saved (DM_GLSLC_CAPTURE), in its LiveContainer data folders: the ones
    whose LCContainerInfo.plist names the game's bundle ID (dev.ounce-nx.game.<title ID>)"""
    import plistlib
    want = f'dev.ounce-nx.game.{title_id.lower()}'
    out = {}
    for c in (Path.home() / 'Documents/Data/Application').glob('*'):
        try:
            with open(c / 'LCContainerInfo.plist', 'rb') as f: info = plistlib.load(f)
        except (OSError, ValueError, plistlib.InvalidFileException): continue
        if str(info.get('appIdentifier', '')).lower() != want: continue
        for f in (c / 'Documents/glslc_capture').glob('*.glslc'):
            if f.is_file() and len(f.stem) == 16: out.setdefault(f.name, f)
    return sorted(out.values())


RATE_FILE = 'rewrite_rate.json'
RATE_DEFAULT = 4.0   # seconds per MB of module file, before this iPhone has rewritten anything


def rate_path():
    return Path(os.environ.get('OUNCE_APP_SUPPORT') or Path.home() / 'Library/Application Support') / 'Ounce' / RATE_FILE


def estimated_rewrite(b, real, items, jobs, make_cmd, log_path, env, tool, poll):
    """nxnative's rewrite with a progress estimate: the modules run one after another here (run_python is serialized),
    each expected to take its file's size times the learnt rate; the stage's count is per mille, as an estimate."""
    import json, threading
    sizes = {}
    for m in items:
        try: sizes[m] = max(os.path.getsize(make_cmd(m)[2]), 1)
        except (OSError, IndexError): sizes[m] = 1 << 20
    total = sum(sizes.values())
    try: rate = float(json.loads(rate_path().read_text())['seconds_per_mb'])
    except (OSError, ValueError, KeyError, TypeError): rate = RATE_DEFAULT
    state = {'done': 0, 'since': time.monotonic(), 'rate': rate}
    stop = threading.Event()

    def share():
        if state['done'] >= len(items): return 1.0
        cur = items[state['done']]
        expected = max(1.0, sizes[cur] / 2**20 * state['rate'])
        t = time.monotonic() - state['since']
        part = t / expected if t < 0.9 * expected else 0.9 + 0.09 * (1 - 2.718 ** (-(t - 0.9 * expected) / expected))
        return (sum(sizes[m] for m in items[:state['done']]) + min(part, 0.99) * sizes[cur]) / total

    def ticker():
        while not stop.wait(0.5):
            b.PROG.set(done=int(1000 * share()), total=1000, unit='‰', est=True)

    def done(n):
        m = items[n - 1] if 0 < n <= len(items) else None
        if m is not None:
            took = time.monotonic() - state['since']
            measured = took / (sizes[m] / 2**20)
            if sizes[m] >= 1 << 20: state['rate'] = 0.5 * state['rate'] + 0.5 * measured if state['rate'] != RATE_DEFAULT else measured
        state['done'], state['since'] = n, time.monotonic()
        b.PROG.set(done=int(1000 * share()), total=1000, unit='‰', est=True)

    b.PROG.event('ounce_expect', stage='rewrite', seconds=round(total / 2**20 * rate, 1))   # the app's bar takes this time for the stage
    threading.Thread(target=ticker, name='ounce-rewrite-progress', daemon=True).start()
    try:
        return real(items, jobs, make_cmd, log_path, env=env, tool=tool, on_done=done, poll=poll)
    finally:
        stop.set()
        try:
            rate_path().parent.mkdir(parents=True, exist_ok=True)
            rate_path().write_text(json.dumps({'seconds_per_mb': state['rate']}))
        except OSError:
            pass


def output_folder(argv):
    """The folder of the script's -o (Ounce passes a folder: its builds' folder)"""
    for i, a in enumerate(argv[:-1]):
        if a in ('-o', '--out'): return Path(argv[i + 1]).resolve()
    return None


def main(argv):
    root = nxnative_root()
    if '--ounce-parallel-tools' in argv:   # the app's experimental setting: the translator and SPIRV-Cross run side by side (ounce/dotnet/Exports.cs, ounce/spirv_cross/cli.cpp)
        argv = [a for a in argv if a != '--ounce-parallel-tools']
        os.environ['OUNCE_PARALLEL_TOOLS'] = '1'
    environment()
    sys.path.insert(0, str(root / 'scripts'))
    import build_ipa_from_nsp as b
    patch(b, argv)
    return b.cli(argv)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
