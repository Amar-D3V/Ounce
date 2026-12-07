# Embedded Python

The Ounce app runs nxnative's build scripts on the iPhone in an embedded CPython: python.org's official iOS build (Python.xcframework), pinned by version and SHA-256 in `build_ios_python.sh`.

- `build_ios_python.sh <out>`: fetches Python for iOS and builds the packages nxnative's pipeline imports for iOS (arm64): lz4 and zbic (C extension modules), capstone 5 (its binding and libcapstone, with the one architecture nxnative disassembles, ARM64) and fontTools (pure Python). zstd is in Python's standard library from 3.14 (`compression.zstd`).
- `install_in_app.sh`: the app's build phase. Copies the standard library, the packages, Ounce's modules (`ounce/bridge/python`, `app/`) and nxnative's tracked `scripts/` and `dm/` (without the Mac executables) into the bundle, then has Python's own helper turn each extension module into a framework, as iOS requires.
- `app/ounce_app_runner.py`: runs one module for the app as `python -m` would, with its output going to the app (`OuncePython.m`).
- `app/ounce_selfcheck.py`: the app's check that the modules work, subprocess reaches the tool bridge, nx_extract and dmsh_xlate run (OunceTools) and nxnative's build script loads.

Every `subprocess` call nxnative makes goes to the tool bridge (`ounce/bridge`), through `sitecustomize.py`. `ounce/app/prepare.sh` runs `build_ios_python.sh` with the rest of the app's native parts.
