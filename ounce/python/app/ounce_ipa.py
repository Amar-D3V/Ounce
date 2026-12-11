"""Ounce's stand-in for nxnative's dm/ios/tools/build_ipa.sh on the iPhone: it finishes a prebuilt host app instead of
compiling one with Xcode, and packs the IPA the same way.

nxnative's build script runs `bash dm/ios/tools/build_ipa.sh <out.ipa>` with its settings in the environment; the tool
bridge sends that command here (ounce_bridge.SCRIPT_STANDINS). It follows build_ipa.sh for one program:
- the same checks of the rewritten modules, the RomFS and the shader libraries (their chain version and input stamp);
- the game code: build_ipa.sh's gen_embed.py writes embed.S, and the bridge's ounce-embed makes it
  Frameworks/Game.framework, where the host's Ounce runtime finds it (ounce/runtime/OunceGameImage.m), with the
  segment protections gen_embed.py asks of the linker;
- the app's tables in dm/ (program_tables), its Info.plist values and its icon (PNG files named in Info.plist, as
  there is no asset compiler on the iPhone); the shared fonts come with the host (ounce/host/build_host.sh);
- the ad-hoc signature with the entitlements, then pack_ipa.py with the same mappings.
With OUNCE_APP_OUT=<folder>, the app goes there as <bundle ID>.app with the game files cloned into it, and no IPA is
packed (Ounce's launcher runs the app from that folder). Not here yet: games of several programs (PROGRAMS_TSV), the per-game Xcode project (--prepare-xcode), the offline
pipeline archive (it needs a Mac; the device builds those pipelines on its first start).

Environment: build_ipa.sh's (GAME, W, PATCHED, ROMFS, MSL_IOS, GFXAPI, DM_DISPLAY_NAME, DM_BUNDLE_ID, ...), and
OUNCE_HOST_APP: the host app (DmIOS.app, from ounce/host/build_host.sh: the universal one, `all`, or one game's; the
Ounce app carries the universal one); default: $OUNCE_HOSTS/Universal/DmIOS.app (in the app: Application
Support/Ounce/Hosts, unpacked from the app's host.zip).
nxnative's default bundle ID (org.nxnative.<id>) becomes Ounce's, dev.ounce-nx.game.<id>.
"""
import json, os, plistlib, re, shutil, subprocess, sys, time
from pathlib import Path

IOS = Path(__file__).resolve()   # replaced in main: nxnative's dm/ios (the script's own folder's parent)
IOS_TARGET = 'arm64-apple-ios26.0'   # dm/ios/project.yml's deployment target
ENTITLEMENTS = {'com.apple.developer.kernel.increased-memory-limit': True}   # build_ipa.sh's default
ICONS = [('AppIcon60x60@2x.png', 120), ('AppIcon60x60@3x.png', 180), ('AppIcon76x76@2x~ipad.png', 152), ('AppIcon83.5x83.5@2x~ipad.png', 167)]


class Fail(Exception):
    pass


def t(msg):
    print(f'[{time.strftime("%H:%M:%S")}] {msg}', flush=True)


def run(cmd, **kw):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, **kw)
    if r.returncode:
        raise Fail(f'{Path(str(cmd[0])).name} {" ".join(str(c) for c in cmd[1:3])}...: exit {r.returncode}: {(r.stderr or r.stdout).strip()[-600:]}')
    return r.stdout


def py(*args, **kw):
    return run([os.environ.get('DM_PYTHON') or sys.executable, *args], **kw)


def main(argv):
    global IOS
    if argv and argv[0] == '--prepare-xcode': raise Fail('a per-game Xcode project needs a Mac')
    env = os.environ
    for k in ('PROGRAMS_TSV', 'DM_IOS_VARIANT'):
        if env.get(k): raise Fail(f'{k}: not supported by Ounce yet (one program, no speed variant)')
    IOS = Path(env.get('OUNCE_NXNATIVE', '')) / 'dm/ios' if env.get('OUNCE_NXNATIVE') else IOS
    if not (IOS / 'tools/gen_embed.py').is_file():
        IOS = next((Path(p).parent / 'dm/ios' for p in sys.path if p and (Path(p).parent / 'dm/ios/tools/gen_embed.py').is_file()), IOS)
    if not (IOS / 'tools/gen_embed.py').is_file(): raise Fail('nxnative\'s dm/ios is not found (set OUNCE_NXNATIVE)')
    DM = IOS.parent
    game = env.get('GAME') or ''
    if not game: raise Fail('GAME is not set')
    host = Path(env.get('OUNCE_HOST_APP') or Path(env.get('OUNCE_HOSTS', '.')) / 'Universal' / 'DmIOS.app')
    pending = Path(env.get('OUNCE_HOSTS', '.')) / 'host.unpacking'   # the app is still unpacking the host
    if not (host / 'Info.plist').is_file() and pending.exists():
        t('waiting for the host to be unpacked …')
        for _ in range(3600):
            if not pending.exists(): break
            time.sleep(0.5)
    if not (host / 'Info.plist').is_file(): raise Fail(f'no host app (OUNCE_HOST_APP={host}): build it with ounce/host/build_host.sh')
    titles = host / 'ounce-titles.txt'   # a universal host: the games it has profiles for
    if titles.is_file() and game.upper() not in titles.read_text().upper().split(): raise Fail(f'the host has no profile for {game}')
    GD = Path(py(DM / 'games/game.py', 'dir', game).strip())
    gp = lambda key: py(DM / 'games/game.py', game, key).strip()
    W = Path(env['W'])
    pkg = gp('package')
    romfs = Path(env.get('ROMFS') or (W / f'data/{pkg}/RomFS.img'))
    patched = Path(env.get('PATCHED') or (W / f'build/patched_{pkg}'))
    msl_ios = Path(env.get('MSL_IOS') or (W / 'build/ios/dmsh_b'))
    aoc = env.get('AOC', str(W / 'data/aoc'))
    out_ipa = Path(argv[0]) if argv else W.parent / gp('ipa')
    O = W / 'build/ios/ounce'
    marker = gp('romfs_marker')

    nacp = W / 'data/v0/control.nacp'
    if not nacp.is_file(): nacp = romfs.parent / 'control.nacp'
    name = env.get('DM_DISPLAY_NAME') or py(DM / 'tools/nacp.py', nacp).strip()
    vnacp = romfs.parent / 'control.nacp'
    if not vnacp.is_file(): vnacp = W / 'data/v0/control.nacp'
    version = env.get('DM_APP_VERSION') or ''
    if not version:
        try: version = py(DM / 'tools/nacp.py', '--version', vnacp).strip()
        except Fail: t(f'no display version in {vnacp}: the app version is 1.0'); version = '1.0'
    vnacp = Path(env.get('CONTROL') or vnacp)
    bundle_id = env.get('DM_BUNDLE_ID') or f'org.nxnative.{game.lower()}'
    if bundle_id == f'org.nxnative.{game.lower()}': bundle_id = f'dev.ounce-nx.game.{game.lower()}'
    category = gp('app_category')
    show_fps = 'YES' if env.get('DM_SHOW_FPS', '0') in ('1', 'YES') else 'NO'
    lang = env.get('DM_LANG') or 'en-US'

    # check_program
    if not (patched / 'main.fixups.tsv').is_file(): raise Fail(f'no rewritten main in {patched} (run dm/tools/patch_nso.py first)')
    mods = py(DM / 'games/game.py', 'modules', game, patched).split()
    for f in mods:
        if not (patched / f'{f}.patched.bin').is_file() or not (patched / f'{f}.fixups.tsv').is_file(): raise Fail(f'no rewritten module {patched}/{f}')
    py(DM / 'tools/romfs.py', romfs, marker)
    m = re.search(r'^#define DMSH_CHAIN "(.*)"', (DM / 'gfx/nvn/dmsh_chain.h').read_text(), re.M)
    V = env.get('V') or (m.group(1) if m else '')
    lib_has = lambda p: subprocess.run([sys.executable, DM / 'tools/shader_lib.py', 'has', p], capture_output=True).returncode == 0
    gfx = env.get('GFXAPI') or ''
    if not gfx:
        gfx = 'nvn' if lib_has(msl_ios / f'b-{V}') else 'vulkan' if (msl_ios / 'vk/vk_shaders.metallib').is_file() else 'gl' if (msl_ios / 'gl/gl_shaders.metallib').is_file() else 'nvn'
    if gfx == 'nvn':
        if not V or not lib_has(msl_ios / f'b-{V}'): raise Fail(f'no iOS shader libraries {msl_ios}/b-{V}')
        inputs = py(DM / 'gfx/tools/dmsh_chain.py', '--inputs', env=dict(env, DM_GAME=game)).strip()
        stamp = subprocess.run([sys.executable, DM / 'tools/shader_lib.py', 'cat', msl_ios / f'b-{V}', 'inputs.tsv'], capture_output=True, text=True).stdout
        if f'game\t{game}' not in stamp.splitlines() or f'inputs\t{inputs}' not in stamp.splitlines():
            raise Fail(f'the iOS shader libraries {msl_ios}/b-{V} are not a full build from this profile\'s current tables (inputs {inputs})')
        c1 = (GD / 'c1_full.tsv').read_text().split('\n', 1)[0] if (GD / 'c1_full.tsv').is_file() else ''
        if not re.match(rf'^# chain b-{re.escape(V)} inputs {re.escape(inputs)}( |$)', c1):
            raise Fail(f'{GD}/c1_full.tsv is missing or not made from these libraries (chain {V}, inputs {inputs})')
    elif gfx == 'vulkan' and not (msl_ios / 'vk/vk_shaders.metallib').is_file(): raise Fail(f'no iOS Vulkan shader library {msl_ios}/vk')
    elif gfx == 'gl' and not (msl_ios / 'gl/gl_shaders.metallib').is_file(): raise Fail(f'no iOS GL shader library {msl_ios}/gl')
    msl_dir = {'vulkan': 'vk', 'gl': 'gl', 'none': 'none'}.get(gfx, f'b-{V}')
    t(f'app: {name} {version} ({bundle_id}), language {lang}{", frame-rate counter on" if show_fps == "YES" else ""}')

    # The game code: gen_embed.py's assembly, made a framework by the bridge (no assembler or linker)
    t('game code: embed.S → Frameworks/Game.framework (ounce-embed)')
    shutil.rmtree(O, ignore_errors=True)
    gen = O / 'Gen'; (gen / 'dm').mkdir(parents=True)
    jit = romfs.parent / 'jit/jit.img'
    flags = py(IOS / 'tools/gen_embed.py', *(['--jit', jit] if jit.is_file() else []), patched, gen / 'embed.S', *mods, cwd=IOS).split()
    fw = O / 'Game.framework'; fw.mkdir()
    run(['ounce-embed', gen / 'embed.S', '-o', fw / 'Game', *flags, '-target', IOS_TARGET, '-install_name', '@rpath/Game.framework/Game'], cwd=IOS)
    with open(fw / 'Info.plist', 'wb') as f:
        plistlib.dump({'CFBundleExecutable': 'Game', 'CFBundleIdentifier': f'{bundle_id}.Game', 'CFBundleName': 'Game', 'CFBundlePackageType': 'FMWK',
                       'CFBundleShortVersionString': version, 'CFBundleVersion': version, 'CFBundleSupportedPlatforms': ['iPhoneOS'],
                       'MinimumOSVersion': IOS_TARGET.split('ios')[1]}, f)

    # program_tables
    td = gen / 'dm'
    for pat in ('*.fixups.tsv', '*.gates.tsv', '*.cuts.tsv', '*.obs.tsv', '*.exefs.tsv', 'nro.tsv'):
        for f in patched.glob(pat): shutil.copy2(f, td)
    if (patched / 'cheats').is_dir(): shutil.copytree(patched / 'cheats', td / 'cheats', dirs_exist_ok=True)   # bundled cheats (NX2Apple's build_ipa.sh)
    if (patched / 'cheat_trampolines.tsv').is_file(): shutil.copy2(patched / 'cheat_trampolines.tsv', td)
    if gfx == 'nvn':
        for f in ('shader_map.tsv', 'c1_full.tsv'): shutil.copy2(GD / f, td)
        if (GD / 'cb_extent.tsv').is_file(): shutil.copy2(GD / 'cb_extent.tsv', td)
        else: t(f'no {GD}/cb_extent.tsv: the host copies whole uniform bindings')
        for f in ('shader_pairs.tsv', 'pso_pairs.tsv', 'bc3_keep_rgba8.tsv'):
            if (GD / f).is_file(): shutil.copy2(GD / f, td)
    elif gfx != 'none' and (GD / 'shader_map.tsv').is_file(): shutil.copy2(GD / 'shader_map.tsv', td)
    for f in ('pso_manifest.tsv.gz', 'pso_manifest.tsv'):
        if (GD / f).is_file(): shutil.copy2(GD / f, td); break
    else: t(f'no {GD}/pso_manifest.tsv(.gz): no bundled prewarm seed list')
    launcher = py(DM / 'games/settings.py', game, patched, vnacp, td / 'launcher.json', env=dict(env, GFXAPI=gfx)).strip()
    t(f'launcher: {launcher}')
    if vnacp.is_file(): shutil.copy2(vnacp, td / 'control.nacp')
    else: t(f'[RED] no control data at {vnacp}: fs::GetCacheStorageMax fails in the app')
    if gfx == 'nvn': t('no pipeline archive (it is made on a Mac): the device builds its pipeline bases on its first start')
    ld = next((s['default'] for s in json.loads((td / 'launcher.json').read_text())['settings'] if s['env'] == 'DM_LANG'), '')
    if ld and ld != lang: t(f'game language: the game has no {lang}; packing {ld}, its first'); lang = ld
    if env.get('DM_ENV_FILE'): shutil.copy2(env['DM_ENV_FILE'], td / 'env.txt')

    # The app: the host, the game code, the tables, Info.plist and the icon
    t('app: the prebuilt host with the game added')
    app = O / 'DmIOS.app'
    shutil.copytree(host, app, symlinks=True, ignore=shutil.ignore_patterns('_CodeSignature', 'embedded.mobileprovision'))
    (app / 'Frameworks').mkdir(exist_ok=True)
    shutil.rmtree(app / 'Frameworks/Game.framework', ignore_errors=True)
    shutil.move(str(fw), app / 'Frameworks/Game.framework')
    shutil.copytree(td, app / 'dm', dirs_exist_ok=True)
    if not (app / 'dm/font').is_dir():   # a host from before the fonts were in it: make them, where a source font exists
        py(DM / 'tools/make_shared_fonts.py', app / 'dm/font', env.get('STD_FONT', '/System/Library/Fonts/Supplemental/Arial Unicode.ttf'))
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    info.update(CFBundleIdentifier=bundle_id, CFBundleDisplayName=name, CFBundleShortVersionString=version, CFBundleVersion=version,
                LSApplicationCategoryType=category, DMShowFPS=show_fps, DMLanguage=lang, DMTitleID=game)
    prewarm = env.get('DM_PREWARM_UPLOAD_URL')
    if prewarm is None and (DM / 'services/prewarm-inbox/endpoint.txt').is_file(): prewarm = (DM / 'services/prewarm-inbox/endpoint.txt').read_text().strip()
    if gfx == 'nvn' and prewarm: info['DMPrewarmUploadURL'] = prewarm
    commit = (DM.parent / '.nxnative-commit').read_text().strip() if (DM.parent / '.nxnative-commit').is_file() else ''
    if not commit:   # a checkout (the Mac simulation), as build_ipa.sh reads it
        try:
            commit = run(['git', '-C', DM, 'rev-parse', '--short=12', 'HEAD']).strip()
            if run(['git', '-C', DM, 'status', '--porcelain', '--untracked-files=no']).strip(): commit += '+dirty'
        except (Fail, OSError): commit = ''
    if commit: info['DMCommit'] = commit; t(f'source: {commit}')
    fork = DM / 'fork_patches.txt'   # the engine's NX2Apple patches (scripts/patches.py), as build_ipa.sh sets DMForkPatches
    info['DMForkPatches'] = ','.join(fork.read_text().split()) if fork.is_file() else ''
    if msl_dir.startswith('b-'): info['DMChain'] = msl_dir[2:]
    key = DM.parent / '.ounce-host-key'   # the host this app was finished from: Ounce offers to bring a game to a newer one (ounce/home/OunceRefresh.swift)
    if key.is_file(): info['OunceHostKey'] = key.read_text().strip()
    icon = Path(env.get('DM_ICON') or romfs.parent / 'icon.jpg')
    if icon.is_file():
        for fname, px in ICONS: run(['sips', '-s', 'format', 'png', '-z', px, px, icon, '--out', app / fname])
        info['CFBundleIcons'] = {'CFBundlePrimaryIcon': {'CFBundleIconFiles': ['AppIcon60x60']}}
        info['CFBundleIcons~ipad'] = {'CFBundlePrimaryIcon': {'CFBundleIconFiles': ['AppIcon60x60', 'AppIcon76x76', 'AppIcon83.5x83.5']}}
        t(f'app icon: {icon}')
    else: t(f'no app icon ({icon} not found): the home-screen icon stays blank')
    (app / 'Info.plist').write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))

    # Ad-hoc signatures (the install tool signs again and keeps the entitlements)
    ent = O / 'DmIOS.entitlements'
    if env.get('DM_ENTITLEMENTS'): shutil.copy2(env['DM_ENTITLEMENTS'], ent)
    elif 'DM_ENTITLEMENTS' not in env and (GD / 'app.entitlements').is_file(): shutil.copy2(GD / 'app.entitlements', ent)   # the profile's own
    else: ent.write_bytes(plistlib.dumps(ENTITLEMENTS))
    run(['codesign', '--force', '--sign', '-', app / 'Frameworks/Game.framework/Game'])
    exe = app / info.get('CFBundleExecutable', 'DmIOS')
    run(['codesign', '--force', '--sign', '-', '--entitlements', ent, exe])
    t('entitlements in the executable\'s ad-hoc signature (the install tool re-signs and keeps them)')

    # pack_ipa.py, with build_ipa.sh's mappings
    P = 'Payload/DmIOS.app'
    skip = [a for s in ('_CodeSignature', 'embedded.mobileprovision', 'msl', 'aoc', 'romfs', 'romfs.img', 'romfs.id', 'html', 'jit', 'romfs_programs') for a in ('--skip', f'{P}/{s}')]
    maps = []
    if env.get('DM_COPY_ROMFS', 'YES') == 'NO':
        t('no game files in the IPA (DM_COPY_ROMFS=NO): the app takes Documents/romfs.img')
        if romfs.is_file():
            (O / 'romfs.id').write_text(py('-I', DM / 'tools/romfs_image.py', '--identity', romfs, game, version, pkg or ''))
            maps.append(f'{P}/romfs.id={O / "romfs.id"}')
    elif romfs.is_file(): maps.append(f'{P}/romfs.img={romfs}')
    else: maps.append(f'{P}/romfs={romfs}')
    if aoc and Path(aoc).is_dir(): maps.append(f'{P}/aoc={aoc}'); t(f'add-on content: {" ".join(sorted(os.listdir(aoc)))}')
    if msl_dir != 'none': maps.append(f'{P}/msl/{msl_dir}={msl_ios / msl_dir}')
    # The game's own code (its ExeFS: a few MB) and control data, kept in the app: with the app's romfs.img and aoc/, Ounce
    # builds the game again from the installed app when a newer Ounce needs that (ounce_build.py rebuild_from_app)
    src = romfs.parent
    if (src / 'ExeFS/main.npdm').is_file():
        maps.append(f'{P}/ounce-source/exefs={src / "ExeFS"}')
        for n in ('control.nacp', 'icon.jpg'):
            if (src / n).is_file(): maps.append(f'{P}/ounce-source/{n}={src / n}')
        m = re.fullmatch(r'v(\d+)', src.name)
        (O / 'source-version').write_text(f'{m.group(1) if m else 0}\n')
        maps.append(f'{P}/ounce-source/version={O / "source-version"}')
    maps.append(f'{P}={app}')
    if gfx == 'nvn' and (GD / 'gl_capture.tsv').is_file() and (GD / 'gl_capture.tsv').stat().st_size: maps.append(f'{P}/msl/gl={msl_ios / "gl"}')
    for d, what in (('html', 'offline HTML pages'), ('jit', 'nn::jit image'), ('romfs_programs', 'other programs\' RomFS')):
        if (romfs.parent / d).is_dir(): maps.append(f'{P}/{d}={romfs.parent / d}'); t(f'{what}: {romfs.parent / d}')
    if env.get('OUNCE_APP_OUT'): return finish_app(app, maps, P, Path(env['OUNCE_APP_OUT']), bundle_id, out_ipa)
    t('pack IPA (already-compressed game files stored, everything else deflated)')
    opts = ['--store', gp('zip_store')]
    if env.get('IOS_PULL', '1') != '1': opts += ['--skip-suffix', '_bp.metallib']
    if env.get('DM_SHADER_FILES', '0') == '1': opts.append('--shader-files')
    r = subprocess.run([sys.executable, IOS / 'tools/pack_ipa.py', out_ipa, *opts, *skip, *maps])
    if r.returncode: raise Fail('pack_ipa')
    t(f'done: {out_ipa} ({out_ipa.stat().st_size / 2**30:.1f} GB)')
    return 0


def clone(src, dst):
    """APFS's copy-on-write clone of a file or a folder (instant, no space until one side changes), else a copy"""
    import ctypes
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.is_dir() and not dst.is_symlink(): shutil.rmtree(dst)
    elif dst.exists() or dst.is_symlink(): dst.unlink()
    try:
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.clonefile(os.fsencode(src), os.fsencode(dst), 0) == 0: return
    except (AttributeError, OSError): pass
    if Path(src).is_dir(): shutil.copytree(src, dst, symlinks=True)
    else: shutil.copy2(src, dst)


def finish_app(app, maps, P, out_dir, bundle_id, out_ipa):
    """OUNCE_APP_OUT: the app itself, with the files the IPA would map into it, for Ounce's launcher to take over
    (no archive to pack or unpack). nxnative's build expects an IPA at its output path: a small one says where the app is."""
    t(f'app folder (OUNCE_APP_OUT): {out_dir}')
    for m in maps:
        dest, src = m.split('=', 1)
        if dest == P: continue
        src, rel = Path(src), dest[len(P) + 1:]
        if not src.exists() and Path(f'{src}.img').is_file(): src, rel = Path(f'{src}.img'), rel + '.img'   # shader libraries as one file (shader_lib.py)
        if src.exists(): clone(src, app / rel)
    out_dir.mkdir(parents=True, exist_ok=True)
    final = out_dir / f'{bundle_id}.app'
    if final.exists(): shutil.rmtree(final)
    shutil.move(str(app), final)
    import zipfile
    with zipfile.ZipFile(out_ipa, 'w') as z: z.writestr('Ounce.txt', f'Ounce built this game as an app folder: {final}\n')
    size = sum(f.stat().st_size for f in final.rglob('*') if f.is_file() and not f.is_symlink())
    t(f'done: {final} ({size / 2**30:.1f} GB)')
    return 0


if __name__ == '__main__':
    try: sys.exit(main(sys.argv[1:]))
    except Fail as e:
        t(f'FAIL: {e}'); sys.exit(1)
