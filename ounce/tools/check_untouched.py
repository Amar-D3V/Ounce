#!/usr/bin/env python3
"""Check that Ounce leaves every nxnative file untouched (zero-touch upstream).

Every path in the upstream tree (default: upstream/main) must exist in the checked tree with the same content,
and every path that is not upstream's must lie in Ounce's own space (OWN_PREFIXES). With no --rev the working
tree is checked (tracked files plus untracked, non-ignored ones); with --rev a commit is checked.
Exit code 0: clean; 1: an upstream file is changed or missing, or a file of Ounce's lies outside its space.
Usage: ounce/tools/check_untouched.py [--upstream <ref>] [--rev <commit>]
"""
import argparse, hashlib, subprocess, sys
from pathlib import Path

OWN_PREFIXES = ('ounce/', 'CLAUDE.md', '.github/workflows/ounce-', '.github/README.md')   # the only places Ounce may add files (GitHub reads workflows only from .github/workflows; approved by the owner 2026-12-07)

def git(*args, root):
    return subprocess.run(['git', *args], cwd=root, check=True, capture_output=True, text=True).stdout

def tree(ref, root):   # path -> blob id
    out = {}
    for line in git('ls-tree', '-r', '-z', ref, root=root).split('\0'):
        if not line: continue
        meta, path = line.split('\t', 1)
        mode, kind, blob = meta.split()
        if kind == 'blob': out[path] = blob
    return out

def blob_id(path):   # the id git gives a file's content, without writing it to the object store
    data = path.read_bytes() if not path.is_symlink() else str(path.readlink()).encode()
    return hashlib.sha1(b'blob %d\0' % len(data) + data).hexdigest()

def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--upstream', default='upstream/main')
    ap.add_argument('--rev', help='check this commit instead of the working tree')
    a = ap.parse_args()
    root = Path(git('rev-parse', '--show-toplevel', root='.').strip())
    up = tree(a.upstream, root)
    if a.rev:
        ours = tree(a.rev, root)
    else:
        files = git('ls-files', '-z', '--cached', '--others', '--exclude-standard', root=root).split('\0')
        ours = {f: blob_id(root / f) for f in files if f and ((root / f).exists() or (root / f).is_symlink())}
    changed = sorted(p for p, b in up.items() if p in ours and ours[p] != b)
    missing = sorted(p for p in up if p not in ours)
    stray = sorted(p for p in ours if p not in up and not p.startswith(OWN_PREFIXES))
    for title, paths in (('changed upstream files', changed), ('missing upstream files', missing),
                         ('Ounce files outside ounce/ (move them there)', stray)):
        if paths:
            print(f'{title} ({len(paths)}):')
            for p in paths[:50]: print(f'  {p}')
            if len(paths) > 50: print(f'  ... and {len(paths) - 50} more')
    if changed or missing or stray:
        print('FAIL: Ounce must not change nxnative files; put the change under ounce/ (see ounce/README.md)')
        return 1
    print(f'OK: {len(up)} upstream files untouched against {a.upstream}, {sum(1 for p in ours if p not in up)} Ounce files in its own space')
    return 0

if __name__ == '__main__':
    sys.exit(main())
