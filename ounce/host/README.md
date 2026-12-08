# Ounce host

nxnative's iOS app (dm/ios) built ahead of time for one game profile, with no game in it. Ounce finishes it on the
iPhone: it adds the game code as `Frameworks/Game.framework` (the bridge's `ounce-embed` writes it from nxnative's
`embed.S`), the game's resources and Info.plist values, and signs the app. Linked in:
`ounce/runtime/OunceGameImage.m` (loads Game.framework before the host starts and names it to the loader through
`dm_set_game_image_header`) and `ounce/runtime/OunceMetalSource.m` (compiles the bridge's shader source containers).

`build_host.sh <title ID> <out>` follows dm/ios/tools/build_ipa.sh's project preparation in a work folder (nxnative's
Sources and tools linked, project.yml copied and included by `ounce.yml`), with an empty `embed.S`. Unsigned unless
`OUNCE_TEAM=<team ID>` asks for a development-signed build for testing from the Mac.

`build_host.sh all <out>` builds the universal host, the one Ounce downloads: `universal_profile.py` writes a
game_profile.h with every profile in dm/games, in the form nxnative uses for a multi-program application (macros that
read `dm_game_cur()`), and `ounce_profiles.c`, which gives that table the running game's programs by the app's
`DMTitleID`. The host lists its games in `ounce-titles.txt`. A host for one game is still built with its title ID.

The host carries the stand-ins for the console's shared fonts (`dm/font`), cut by `open_fonts.py` from Noto Sans JP,
SC, TC and KR and Nunito (SIL Open Font License 1.1, its text in `dm/font/OFL.txt`) rather than from macOS's Arial as
nxnative's `make_shared_fonts.py` does, so the hosts can be published (the public repository Amar-D3V/Ounce-Hosts, release `ounce-hosts-<key>`, `host.zip`).
