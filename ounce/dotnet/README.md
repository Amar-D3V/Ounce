# nx_extract and dmsh_xlate on iOS

nxnative's two C# tools, nx_extract (NSP extraction with LibHac) and dmsh_xlate (the shader translator, Ryujinx's), are executables on the Mac. iOS apps cannot start executables, so `OunceTools.csproj` compiles both from their in-repo sources, untouched, into one NativeAOT shared library for `ios-arm64` (one .NET runtime in the app for both), and `Exports.cs` exports `ounce_dotnet_run`: a tool's `Main` with the command's arguments, working directory and environment, its output collected, its static state put back after each run, runs serialized.

The tool bridge's `nx_extract` / `dmsh_xlate` applets (`ounce/bridge/src/applets/dotnet.rs`) open the library from `OUNCE_DOTNET_LIB`, which the app sets. Both tools answer `--source-sha` as their executables do, so nxnative's checks hold: nx_extract from the same embedded sources, dmsh_xlate from the digest `build_ios.sh` stamps (`dmsh_chain.py --xlate-source-sha`).

`build_ios.sh <build folder>` builds `OunceTools.framework` (needs the .NET SDK 10; no iOS workload: `PublishAotUsingRuntimePack`). `ounce/app/prepare.sh` runs it.
