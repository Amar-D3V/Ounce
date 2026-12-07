"""Teach nxnative's shader scripts about Ounce source containers, without changing their files.

The bridge's `metal` / `metallib` write an Ounce source container (MSL source, compiled on the device by
ounce/runtime/OunceMetalSource.m) where Apple's tools write a Metal library. A few scripts read libraries
themselves; this module wraps those functions when their module is imported (an import hook, installed by
`install()` from sitecustomize.py), so a container takes the path a library would:

- proc_group (on iOS): a command's process group, which nxnative uses to stop a tool with everything it started,
  becomes the command alone: the bridge runs it in this process, so there is no group to signal or wait for, and its
  output is read once it has run.
- vol_space (on iOS): free space counts what the system can purge, as on macOS.
- dmsh_side.cut(lib, *groups) splits one compile into a base library and one per group of functions by rewriting
  Apple's library format. A container keeps the source, so each piece is the whole container: the base library
  then also holds the groups' entry points, which the host never asks it for (it looks each function up in the
  library its pipeline names).
"""
import functools, importlib.abc, importlib.machinery, io, os, subprocess, sys

MAGIC = b'OUNCEMSL'


def is_container(data):
    return isinstance(data, (bytes, bytearray, memoryview)) and bytes(data[:8]) == MAGIC


def _patch_dmsh_side(mod):
    orig = mod.cut

    def cut(lib, *groups):
        if is_container(lib):
            return tuple(bytes(lib) for _ in range(len(groups) + 1))
        return orig(lib, *groups)
    cut.__doc__ = orig.__doc__
    cut.__wrapped__ = orig
    mod.cut = cut


def _on_ios():
    return sys.platform == 'ios' or os.environ.get('OUNCE_ON_IOS') == '1'


def _patch_proc_group(mod):
    if not _on_ios(): return

    class Group:
        """proc_group.Group for a command the bridge runs in-process (synchronously, when its result is first asked for)."""

        def __init__(self, cmd, grace=None, drain=None, **popen):
            self.grace = mod.GRACE if grace is None else grace
            self.drain = mod.DRAIN if drain is None else drain
            self.paused, self.stragglers, self.done = False, [], False
            popen.pop('start_new_session', None)
            self.p = subprocess.Popen([str(c) for c in cmd], **popen)
            self.pgid = -1

        def __enter__(self): return self

        def __exit__(self, kind, exc, tb):
            if kind is None and not self.done: self.finish()
            if self.p.stdout: self.p.stdout.close()
            return False

        def pause(self): self.paused = True
        def resume(self): self.paused = False
        def stop(self, sig=None): self.p.wait(); self.done = True

        def finish(self):
            rc = self.p.wait(); self.done = True
            return rc

        def lines(self):
            out, _ = self.p.communicate()
            assert out is not None, 'lines() reads a group started with stdout=PIPE'
            text = out.decode('utf-8', 'replace') if isinstance(out, bytes) else out
            for line in io.StringIO(text.replace('\r\n', '\n').replace('\r', '\n'), newline=None):
                yield line

    mod.Group = Group
    mod.members = lambda pgid: []
    mod.stop_all = lambda groups, sig=None: None


def _patch_vol_space(mod):
    """Free space as on macOS: the volume's capacity for important usage, which counts what the system can purge (an
    iPhone keeps most of its free space purgeable). nxnative asks CoreFoundation for it only where sys.platform is
    'darwin'; iOS has the same CoreFoundation."""
    if sys.platform != 'ios': return
    load = mod._cf.__wrapped__

    @functools.cache
    def _cf():
        real, sys.platform = sys.platform, 'darwin'
        try: return load()
        finally: sys.platform = real
    mod._cf = _cf


PATCHES = {'dmsh_side': _patch_dmsh_side, 'proc_group': _patch_proc_group, 'vol_space': _patch_vol_space}


class _Loader(importlib.abc.Loader):
    def __init__(self, inner, patch):
        self.inner, self.patch = inner, patch

    def create_module(self, spec):
        return self.inner.create_module(spec)

    def exec_module(self, module):
        self.inner.exec_module(module)
        self.patch(module)


class _Finder(importlib.abc.MetaPathFinder):
    def find_spec(self, name, path, target=None):
        patch = PATCHES.get(name)
        if not patch: return None
        spec = importlib.machinery.PathFinder.find_spec(name, path)
        if spec is None or spec.loader is None: return None
        spec.loader = _Loader(spec.loader, patch)
        return spec


def install():
    """Patch the modules above when they are imported (and now, if they already are)."""
    if not any(isinstance(f, _Finder) for f in sys.meta_path):
        sys.meta_path.insert(0, _Finder())
    for name, patch in PATCHES.items():
        if name in sys.modules: patch(sys.modules[name])
