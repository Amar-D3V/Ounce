# spirv-cross for iOS

nxnative translates Vulkan games' SPIR-V with its pinned SPIRV-Cross (`dm/gfx/tools/spirv_cross_bin/build.sh`). iOS cannot run that executable, so `build.sh` builds the same commit, with the same patch and version string, as a library the tool bridge calls in-process:

- `cli.cpp`: SPIRV-Cross's own `main.cpp`, compiled with `main` and `exit` renamed, behind `ounce_spirv_cross_run` / `ounce_spirv_cross_free` (the signature of `ounce/dotnet`'s entry point): one run at a time, in the command's working directory, its standard output and error collected.
- `build.sh <build folder> ios|macos`: `OunceSpirvCross.framework` for the app, or `spirv-cross-macos/libOunceSpirvCross.dylib` for the Mac simulation. `ounce/app/prepare.sh` runs it.
