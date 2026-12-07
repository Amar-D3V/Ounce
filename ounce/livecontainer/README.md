# LiveContainer in Ounce

Ounce is built on [LiveContainer](https://github.com/LiveContainer/LiveContainer) (AGPL-3.0), which runs an app's code
inside its own process: the games Ounce builds run there, signed with the person's development certificate, without JIT.
The Ounce app as a whole is therefore licensed under the AGPL-3.0.

- `LIVECONTAINER`: the repository and the commits used (LiveContainer and its litehook submodule).
- `build.sh <build folder>`: fetches that source, copies Ounce's home screen (`ounce/home`) into its SwiftUI framework,
  applies `patches/` and builds its frameworks for the Ounce app (`ounce/app/prepare.sh` calls it).
- `patches/0001-home-screen.patch`: the app opens Ounce's home screen; LiveContainer's own views stay underneath it and
  open from its LiveContainer button.

The Ounce app's executable is LiveContainer's launcher (`main.c`); its Info.plist is LiveContainer's with Ounce's name,
icon and bundle ID. LiveContainer's app extensions are left out (each would need an App ID of its own).
