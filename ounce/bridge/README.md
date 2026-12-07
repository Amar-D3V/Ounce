# Ounce tool bridge

nxnative's pipeline calls command-line tools: Xcode's (`xcrun`, `plutil`, `codesign`, `clang`, `ld`, `metal`, `xcodebuild`) and others. iOS apps cannot start processes, so on the iPhone the bridge runs each of them inside the app, with open-source replacements. nxnative's files stay untouched: the embedded Python's `subprocess` is routed here by `python/sitecustomize.py` (with `python/ounce_patches.py`, which makes nxnative's shader split, `dmsh_side.cut`, take Ounce source containers), and the embedded shell will hand its commands here the same way.

## Tools

| Tool | Replacement | State |
|---|---|---|
| `plutil` | `plist` crate | done: `-lint`, `-convert xml1/binary1/json`, `-insert`, `-replace`, `-remove`, `-extract`, `-p` |
| `codesign` | `apple-codesign` crate (rcodesign) | done: ad-hoc signing with entitlements (DER form included), `-d --entitlements`, `-v` |
| `xcrun` | the bridge itself | done: `-sdk`, `--find`, `--show-sdk-*` (from `OUNCE_SDK_<SDK>_*`), running a tool by name |
| `clang` + `ld` on `embed.S` | `ounce-embed` | done: lays gen_embed.py's sections out as a data-only dylib, identical to Apple's `ld` output apart from version fields (`tests/embed_mac.sh`) |
| `metal`, `metallib` | the device's Metal compiler | done: they write an Ounce source container, which `ounce/runtime` compiles on the device when the game loads it (no `-fwrapv` there) |
| `sips` | `image` crate | done: `-s format png/jpeg`, `-z`, `-Z`, `--out` (the app icon) |
| `nx_extract`, `dmsh_xlate`, `spirv-cross` | `libtool` applet: the in-process libraries named by `OUNCE_DOTNET_LIB` (`ounce/dotnet`) and `OUNCE_SPIRV_CROSS_LIB` (`ounce/spirv_cross`) | done |
| `python3` | `python/ounce_inprocess.py`: the same interpreter | done |
| `bash dm/ios/tools/build_ipa.sh` | `ounce/python/app/ounce_ipa.py` (`SCRIPT_STANDINS` in `python/ounce_bridge.py`) | done, one program per game |
| `clang`, `make`, `xcodegen`, `xcodebuild` for the host | not on the iPhone: the host framework is built ahead of time per game profile | planned |
| other `bash` scripts | `brush` | planned, if a build path needs one |

`zip` and `zstd` need no bridge: nxnative uses Python's `zipfile` and `compression.zstd` / `backports.zstd` for them.

## Interfaces

- Rust: `ounce_bridge::run(&Invocation) -> Output`.
- C (the app, ctypes): `ounce_bridge_run(argv, argc, cwd, envp, stdin, stdin_len, &out)`, `ounce_bridge_output_free(&out)`, `ounce_bridge_provides(name)`.
- Python: `python/ounce_bridge.py` (`run`, `provides`, `install`). On iOS every `subprocess` call goes to the bridge; on the Mac only with `OUNCE_BRIDGE=1` and only for the tools it provides.
- `ounce-tool <tool> <args>` (or a link named after the tool): the bridge as an executable, for the Mac.

## Building and checking

```sh
cargo build --release                                   # Mac: ounce-tool, libounce_bridge.dylib
cargo build --release --target aarch64-apple-ios --lib  # iPhone: libounce_bridge.a
tests/compare_apple.sh <target>/release/ounce-tool      # the same commands through Apple's tools and the bridge
python3 tests/test_python.py <target>/release/libounce_bridge.dylib
```

Keep the build output out of the home folder: set `CARGO_TARGET_DIR` to a folder on another drive or a temporary one.
