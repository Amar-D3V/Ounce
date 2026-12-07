"""Teach nxnative's shader scripts about Ounce source containers, without changing their files.

The bridge's `metal` / `metallib` write an Ounce source container (MSL source, compiled on the device by
ounce/runtime/OunceMetalSource.m) where Apple's tools write a Metal library. A few scripts read libraries
themselves; this module wraps those functions when their module is imported (an import hook, installed by
`install()` from sitecustomize.py), so a container takes the path a library would:

- dmsh_side.cut(lib, *groups) splits one compile into a base library and one per group of functions by rewriting
  Apple's library format. A container keeps the source, so each piece is the whole container: the base library
  then also holds the groups' entry points, which the host never asks it for (it looks each function up in the
  library its pipeline names).
"""
import importlib.abc, importlib.machinery, sys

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


PATCHES = {'dmsh_side': _patch_dmsh_side}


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
