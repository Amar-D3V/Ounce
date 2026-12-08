# Embedded Python

The Ounce app runs nxnative's build scripts on the iPhone in an embedded CPython: python.org's official iOS build (Python.xcframework), pinned by version and SHA-256 in `build_ios_python.sh`.

- `build_ios_python.sh <out>`: fetches Python for iOS and builds the packages nxnative's pipeline imports for iOS (arm64): lz4 and zbic (C extension modules), capstone 5 (its binding and libcapstone, with the one architecture nxnative disassembles, ARM64) and fontTools (pure Python). zstd is in Python's standard library from 3.14 (`compression.zstd`).
- `install_in_app.sh`: the app's build phase. Copies the standard library, the packages, Ounce's modules (`ounce/bridge/python`, `app/`) and nxnative's tracked `scripts/` and `dm/` into the bundle, with the Mac executables there only as `nxnative-tools/*.gz` (nxnative fingerprints them by their bytes; the app runs their in-process builds), then has Python's own helper turn each extension module into a framework, as iOS requires.
- `app/ounce_app_runner.py`: runs one module for the app as `python -m` would, with its output going to the app (`OuncePython.m`).
- `app/ounce_build.py`: a game's build on the iPhone, `ounce_build <build_ipa_from_nsp.py's arguments>`: nxnative's own script, in a writable copy of its tree (Application Support, with the Mac tools unpacked), without the checks for Mac tools, with worker processes as threads. In the app: `--ounce-build ...` (paths that start with `Documents/` are the app's), output in `Documents/build.txt`.
- `app/ounce_ipa.py`: what the bridge runs for nxnative's `dm/ios/tools/build_ipa.sh`: the game's prebuilt host (`Application Support/Ounce/Hosts/Universal/DmIOS.app`, from `ounce/host`, unpacked by the home screen from the app's `host.zip`) gets the game code as `Frameworks/Game.framework` (the bridge's `ounce-embed`), the tables, Info.plist values and icon PNGs, an ad-hoc signature with the entitlements, and is packed by nxnative's `pack_ipa.py`.
- `app/ounce_selfcheck.py`: the app's check that the modules work, subprocess reaches the tool bridge, nx_extract and dmsh_xlate run (OunceTools) and nxnative's build script loads.

Every `subprocess` call nxnative makes goes to the tool bridge (`ounce/bridge`), through `sitecustomize.py`; a Python command runs in this interpreter (`ounce_inprocess.py`).

On a Mac, the same chain runs in iPhone mode with `OUNCE_ON_IOS=1`, the bridge and tool libraries built for macOS in `OUNCE_BRIDGE_LIB`, `OUNCE_DOTNET_LIB`, `OUNCE_SPIRV_CROSS_LIB`, and `PYTHONPATH=ounce/bridge/python:ounce/python/app`: `python -m ounce_build ...`. `ounce/app/prepare.sh` runs `build_ios_python.sh` with the rest of the app's native parts.
