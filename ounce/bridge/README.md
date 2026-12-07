# Ounce tool bridge

nxnative's pipeline calls command-line tools: Xcode's (`xcrun`, `plutil`, `codesign`, `clang`, `ld`, `metal`, `xcodebuild`) and others. iOS apps cannot start processes, so on the iPhone the bridge runs each of them inside the app, with open-source replacements. nxnative's files stay untouched: the embedded Python's `subprocess` is routed here by `python/sitecustomize.py`, and the embedded shell will hand its commands here the same way.

## Tools

| Tool | Replacement | State |
|---|---|---|
| `plutil` | `plist` crate | done: `-lint`, `-convert xml1/binary1/json`, `-insert`, `-replace`, `-remove`, `-extract`, `-p` |
| `codesign` | `apple-codesign` crate (rcodesign) | done: ad-hoc signing with entitlements (DER form included), `-d --entitlements`, `-v` |
| `xcrun` | the bridge itself | done: `-sdk`, `--find`, `--show-sdk-*` (from `OUNCE_SDK_<SDK>_*`), running a tool by name |
| `clang`, `ld` | LLVM Clang and `lld` as libraries | planned |
| `metal`, `metallib` | the device's Metal compiler | done: they write an Ounce source container, which `ounce/runtime` compiles on the device when the game loads it (no `-fwrapv` there) |
| `make`, `xcodegen`, `xcodebuild` | build recipe recorded on the Mac | planned |
| `bash` | `brush` | planned |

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
