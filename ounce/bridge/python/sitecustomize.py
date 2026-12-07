"""Loaded by the embedded Python at start-up (it is on sys.path): routes subprocess calls to Ounce's tool bridge."""
try:
    import ounce_bridge
    ounce_bridge.install()
except Exception as e:   # never stop the interpreter from starting; the first subprocess call will fail instead
    import sys
    print(f'[RED] ounce_bridge: not installed: {e}', file=sys.stderr)
