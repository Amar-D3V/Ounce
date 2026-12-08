# Ounce

Ounce is a fork of [nxnative](https://github.com/seedds/nxnative) whose goal is to build a game's iOS app (IPA) on the iPhone itself, with no Mac. nxnative's pipeline (extract, rewrite the code, translate the shaders, build the host, pack the IPA) runs unchanged; the Xcode tools it calls are served on iOS by a Rust bridge that runs open-source replacements inside the app's own process. The app is a modified LiveContainer with a console-style home screen: it builds a game from its files, installs it into LiveContainer and starts it there.

## Zero-touch upstream

Ounce never edits a file that comes from nxnative. That keeps every update a conflict-free merge.

- `upstream` is nxnative (`https://github.com/seedds/nxnative.git`, pushing disabled). Update with `ounce/tools/sync_upstream.sh`.
- Everything of Ounce's lives under `ounce/`; the only other files of its own are `CLAUDE.md` at the root, its workflows `.github/workflows/ounce-*.yml` and its page on GitHub, `.github/README.md` (GitHub shows it instead of nxnative's `README.md`).
- `ounce/tools/check_untouched.py` fails when an upstream file differs from upstream, is missing, or when an Ounce file lies outside `ounce/`. Run it before every commit.
- Behaviour is changed from the outside: through the options and environment variables nxnative already offers (`--bundle-id`, `DM_BUNDLE_ID`, `DM_DISPLAY_NAME`, `DM_PYTHON`, `DM_ENTITLEMENTS`, ...), through tools on `PATH`, and on iOS through a `sitecustomize.py` that routes `subprocess` to the bridge.
- When an upstream file truly has to change: a patch in `ounce/patches/`, applied only to a build copy, or a pull request to nxnative.

## Bundle IDs

All of Ounce's bundle IDs start with `dev.ounce-nx` (the ounce-nx.dev domain):

| Bundle | ID |
|---|---|
| the Ounce app | `dev.ounce-nx.app` |
| its JIT helper extension | `dev.ounce-nx.app.StikJITHelper` |
| a game IPA Ounce builds | `dev.ounce-nx.game.<base game title ID in lowercase>` (nxnative's `--bundle-id` / `DM_BUNDLE_ID`; its own default is `org.nxnative.<title ID>`) |

## Layout

| Path | Contents |
|---|---|
| `ounce/tools/` | upstream sync and the zero-touch check |
| `ounce/ios/JIT/` | the JIT enabler (StikJIT) |
| `ounce/bridge/` | the Rust bridge: plutil, codesign, xcrun, metal and metallib so far (see its README) |
| `ounce/runtime/` | code linked into the game's executable: compiles the bridge's shader source containers on the device (see its README) |
| `ounce/app/` | the Ounce iOS app (`dev.ounce-nx.app`): LiveContainer's launcher with OunceBuild.framework (the embedded Python and the build). `prepare.sh` builds what it embeds, `open_in_xcode.sh` opens it in Xcode, `build_ipa.sh` builds an unsigned IPA |
| `ounce/home/` | the home screen (SwiftUI, compiled into LiveContainer's views): the games, adding one (its files and prod.keys from Files), the build's steps, the host's download, settings; text in `Ounce.xcstrings` |
| `ounce/account/` | the Apple ID sign-in that gets the signing certificate and fresh profiles on the iPhone (isideload, idevice; see its README) |
| `ounce/livecontainer/` | LiveContainer (AGPL-3.0) at a pinned commit, built with the home screen and the patches in `patches/` (`build.sh`) |
| `ounce/python/` | the embedded Python, and the game build on the iPhone (`ounce_build.py`, `ounce_ipa.py`; see its README) |
| `ounce/dotnet/`, `ounce/spirv_cross/` | nx_extract, dmsh_xlate and spirv-cross as libraries for iOS |
| `ounce/host/` | nxnative's iOS host built without a game, one for every game profile (`build_host.sh all`; GitHub Actions: `.github/workflows/ounce-hosts.yml`, on the release `ounce-hosts-<host_key.sh>` of the public repository Amar-D3V/Ounce-Hosts, which the app downloads from without a token) |
| `ounce/patches/` | unavoidable patches to upstream files, applied to build copies only (none yet) |

## Bridge: Xcode tools and their replacements on iOS

iOS apps cannot start processes, so every tool runs as a library inside the app.

| nxnative calls | On iOS |
|---|---|
| `bash dm/ios/tools/build_ipa.sh` | `ounce/python/app/ounce_ipa.py`: the prebuilt host plus the game (the script's other `bash` uses are not on the build's path) |
| `python3` | embedded CPython 3.15 with Capstone; a Python command runs in the same interpreter, worker processes as threads |
| `clang`, `ld` (embedded game code) | none needed: `ounce-embed` writes the game code as a data-only framework (the loader reads it through `dm_set_game_image_header`) |
| `clang`, `make`, `xcodegen`, `xcodebuild` (the host) | none on the iPhone: the host has no game data, so it is built ahead of time as a framework per game profile (GitHub Actions) |
| `xcrun metal`, `metallib` | the device's own Metal compiler |
| `codesign` | `apple-codesign` (ad hoc, with entitlements) |
| `plutil`, `zip`, `zstd` | the `plist`, `zip` and `zstd` crates |
| `actool`, `sips` | not needed: the icon is PNG files in `CFBundleIcons`, scaled by the bridge's `sips` |
| `nx_extract`, `dmsh_xlate` | the same C# sources, NativeAOT for iOS (`ounce/dotnet`) |
| `spirv-cross` | the same pinned SPIRV-Cross, built as a library for iOS (`ounce/spirv_cross`) |

## Languages

Code, comments and commits are in English. The app's text is localized through a String Catalog.
