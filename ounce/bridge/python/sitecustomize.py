"""Loaded by the embedded Python at start-up (it is on sys.path): routes subprocess calls to Ounce's tool bridge and
teaches nxnative's shader scripts about Ounce source containers (ounce_patches.py)."""
try:
    import ounce_bridge, ounce_patches
    ounce_bridge.install()
    ounce_patches.install()
    if ounce_bridge._ON_IOS:   # no worker processes on iOS: threads instead
        import ounce_inprocess
        ounce_inprocess.install_pools()
except Exception as e:   # never stop the interpreter from starting; the first subprocess call will fail instead
    import sys
    print(f'[RED] ounce_bridge: not installed: {e}', file=sys.stderr)
