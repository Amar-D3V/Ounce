"""Checks, inside the Ounce app on the iPhone, that the embedded Python can run nxnative's build scripts: the modules
the pipeline needs import and work, subprocess calls reach the tool bridge, and nxnative's build script loads.
Usage (in the app): ounce_selfcheck <nxnative folder>
"""
import os, platform, subprocess, sys, tempfile, time

failed = []


def check(name, f):
    t = time.perf_counter()
    try:
        got = f()
        print(f'  ok    {name}: {got} ({(time.perf_counter() - t) * 1000:.0f} ms)')
    except Exception as e:
        failed.append(name)
        print(f'  FAIL  {name}: {type(e).__name__}: {e}')


def capstone_check():
    import capstone
    md = capstone.Cs(capstone.CS_ARCH_ARM64, capstone.CS_MODE_ARM)
    # mov x0, #1; ret
    insns = [f'{i.mnemonic} {i.op_str}'.strip() for i in md.disasm(bytes.fromhex('200080d2c0035fd6'), 0)]
    assert insns == ['mov x0, #1', 'ret'], insns
    return f'capstone {capstone.__version__}: {"; ".join(insns)}'


def lz4_check():
    import lz4.block
    data = b'Ounce ' * 1000
    packed = lz4.block.compress(data, store_size=False)
    assert lz4.block.decompress(packed, uncompressed_size=len(data)) == data
    return f'{len(data)} -> {len(packed)} bytes and back'


def zstd_check():
    from compression import zstd
    data = b'nxnative ' * 1000
    assert zstd.decompress(zstd.compress(data)) == data
    return 'compression.zstd round trip'


def zbic_check():
    import zbic
    return f'zbic module {", ".join(n for n in dir(zbic) if not n.startswith("_"))}'


def fonttools_check():
    import fontTools
    from fontTools.ttLib import TTFont   # noqa: F401
    return f'fontTools {fontTools.version}'


def bridge_check():
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, 't.plist')
        with open(p, 'w') as f:
            f.write('<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>Ounce</key><string>on the iPhone</string></dict></plist>\n')
        r = subprocess.run(['plutil', '-convert', 'binary1', p], capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
        r = subprocess.run(['plutil', '-extract', 'Ounce', 'raw', p], capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
        tools = subprocess.run(['xcrun', '--version'], capture_output=True, text=True)
        return f'subprocess -> bridge: plutil read "{r.stdout.strip()}"; xcrun exit {tools.returncode}'


def dotnet_check(root):
    """nx_extract and dmsh_xlate (OunceTools) through the bridge, each built from the sources nxnative's scripts expect"""
    sys.path.insert(0, os.path.join(root, 'dm', 'gfx', 'tools'))
    import dmsh_chain
    got = []
    for tool in ('nx_extract', 'dmsh_xlate'):
        r = subprocess.run([tool, '--source-sha'], capture_output=True, text=True)
        assert r.returncode == 0, f'{tool}: exit {r.returncode}: {r.stderr.strip()}'
        got.append(f'{tool} {r.stdout.strip()}')
    want = dmsh_chain.xlate_source_sha(os.path.join(root, 'dm', 'gfx'))
    assert got[1].endswith(want), f'dmsh_xlate was built from other sources than these ({want})'
    return ', '.join(got)


def nxnative_check(root):
    sys.path.insert(0, os.path.join(root, 'scripts'))
    import build_ipa_from_nsp as b
    from pathlib import Path
    repo = b.find_repo(Path(root, 'scripts'))
    profiles = os.path.join(root, 'dm', 'games')
    n = sum(1 for e in os.scandir(profiles) if e.is_dir() and len(e.name) == 16)
    return f'build_ipa_from_nsp loads ({len([k for k in vars(b) if not k.startswith("_")])} names), repo {repo}, {n} game profiles'


def yaz0_check(root):
    """nxnative's C Yaz0 decoder (shader_split.py), which the app carries compiled (ounce_patches.py: native_c)"""
    import ctypes
    sys.path.insert(0, os.path.join(root, 'dm', 'tools'))
    import native_c
    lib = native_c.load(os.path.join(root, 'dm', 'gfx', 'tools', 'yaz0.c'))
    assert lib is not None, 'no C Yaz0 decoder: shader_split.py decodes in Python, on one core'
    data = bytes(range(256)) * 4
    stream = b'Yaz0' + len(data).to_bytes(4, 'big') + bytes(8) + b''.join(b'\xff' + data[i:i + 8] for i in range(0, len(data), 8))
    out = ctypes.create_string_buffer(len(data))
    assert lib.dm_yaz0(stream, len(stream), out, len(data)) == 0 and out.raw == data, 'the C Yaz0 decoder decodes wrongly'
    return 'C decoder'


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else ''
    print(f'Python {platform.python_version()} on {sys.platform} ({platform.machine()}), {os.cpu_count()} cores')
    check('capstone', capstone_check)
    check('lz4', lz4_check)
    check('zstd', zstd_check)
    check('zbic', zbic_check)
    check('fontTools', fonttools_check)
    check('tool bridge', bridge_check)
    if root:
        check('nx_extract, dmsh_xlate', lambda: dotnet_check(root))
        check('nxnative scripts', lambda: nxnative_check(root))
        check('yaz0', lambda: yaz0_check(root))
    print('all checks passed' if not failed else f'{len(failed)} failed: {", ".join(failed)}')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
