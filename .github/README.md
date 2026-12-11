<p align="center">
  <img src="../ounce/docs/icon.png" width="128" alt="Ounce">
</p>

<h1 align="center">Ounce</h1>

<p align="center">
  Build native iOS ports of the Switch games you own, right on your iPhone. No Mac, no PC.
</p>

<p align="center">
  <a href="https://github.com/Amar-D3V/Ounce/releases"><b>Download</b></a> ·
  <a href="https://heyflorin.github.io/nx-game-list/">Game list</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="#for-developers">For developers</a>
</p>

> [!WARNING]
> Ounce is an **alpha**. Expect rough edges, and keep your game dumps and keys backed up somewhere else.

## What it does

[nxnative](https://github.com/seedds/nxnative) turns a Switch game into a native iOS app: it rewrites the game's
code for the iPhone's CPU and translates its shaders for Metal, so the game runs as a real app instead of in an
emulator. Normally that takes a Mac with Xcode. Ounce runs the whole nxnative pipeline on the iPhone itself:

1. You pick the game's files (NSP or XCI, plus its update if you like) and your `prod.keys` in the Files app.
2. Ounce extracts the game, rewrites its code and translates its shaders, with a progress bar that tells you how
   long is left.
3. The finished game appears in Ounce's library, signed with your own certificate, and starts from there.

From a game's details you can export and import its saves (JKSV .zip), load cheats for its exact build from
[switch-cheats-db](https://github.com/HamletDuFromage/switch-cheats-db), add RomFS mods, and bring a game built with an
older Ounce up to date in seconds, without its files. Ounce tells you when a new release is out.

Ounce is built on [LiveContainer](https://github.com/LiveContainer/LiveContainer), so every game runs inside Ounce:
one sideloaded app, as many games as you like. It also looks after its own signature: it gets a certificate from
Apple with your Apple ID and refreshes itself and your games every week, like SideStore does.

## Bring your own games

Ounce contains **no games and no keys**, and never downloads them. You need:

- games you own, dumped from **your own** Switch, and
- the `prod.keys` dumped from **your own** Switch.

Please don't ask for games or keys in the issues.

## Requirements

| | |
|---|---|
| iPhone | best on an iPhone 15 Pro or newer (A17 Pro chip or later) or an iPad with an M1 chip or later. Older iPhones work too: their GPUs cannot read the games' compressed textures, so the engine converts them (NX2Apple's BC→ASTC transcoding), which costs loading time and memory. iOS 17.4 or later; tested on an iPhone 15 Pro with iOS 27 |
| Free space | about twice the game's size plus 6 GB while it builds (Ounce checks before it starts) |
| Apple ID | a free one is enough |
| Sideloading | [SideStore](https://sidestore.io) or [AltStore](https://altstore.io) to install Ounce |
| Weekly refresh | [LocalDevVPN](https://apps.apple.com/app/id6755608044) and Developer Mode |
| Games | Switch games as NSP or XCI; see the [community game list](https://heyflorin.github.io/nx-game-list/) |

Keep Ounce open while a game builds; it keeps the screen on for you.

## Getting started

### 1. Install Ounce

Download `Ounce-v<version>.ipa` from [Releases](https://github.com/Amar-D3V/Ounce/releases) and install it with
SideStore or AltStore. Turn on Developer Mode if iOS asks (Settings › Privacy & Security › Developer Mode).

### 2. Set it up

On its first start Ounce walks you through two steps. You can skip either; the library offers it again at the top.

- **Signature.** iOS only starts apps signed with a certificate from Apple. The easiest way is to sign in with the
  Apple ID you installed Ounce with: Ounce asks Apple for a development certificate, exactly as Xcode, SideStore
  and AltStore do. Your password only goes to Apple ([why a free Apple ID can do this](https://developer.apple.com/support/compare-memberships/)).
  You can also take the certificate over from SideStore or AltStore, or import a `.p12`.
- **Pairing.** On iOS 27, Ounce pairs with your iPhone itself: tap *Pair this iPhone*, open Settings › Privacy &
  Security › Developer Mode, tap *Ounce* and type the code Ounce shows. On older iOS versions, import a pairing file
  made on a computer. With the pairing and LocalDevVPN on, Ounce installs the profile for a new certificate itself
  and refreshes itself and your games every week.

Everything can be checked and changed later in Ounce's settings, which also start the setup again.

### 3. Add a game

Tap **+**, pick the game's NSP or XCI (and its update), and your `prod.keys` the first time. Ounce keeps a copy of the
keys for the next games. The build runs in the library with its own progress page; when it's done, tap the game to
play.

## FAQ

**Is this an emulator?**
No. nxnative recompiles the game for the iPhone, and Ounce does that on the device. The game then runs natively.

**Why does Ounce want my Apple ID?**
Only to get the free development certificate iOS needs to start apps you install yourself, and fresh profiles every
week. Ounce signs in with Apple directly. It keeps the password in this iPhone's keychain only, so the weekly refresh
needs no typing. Apple's sign-in needs device data from a community server (ani.iloader.app), which never sees your
password.

**The refresh says LocalDevVPN is off.**
Open LocalDevVPN and turn it on, then try again. Ounce reaches the iPhone's own services through it.

**The refresh says the iPhone no longer accepts the pairing.**
Pair again in Settings › Pairing. This happens when the pairing was removed in iOS's settings or replaced by another.

**My game is not supported.**
Ounce can only build games nxnative supports; check the [community game list](https://heyflorin.github.io/nx-game-list/). New games come from nxnative,
and Ounce picks them up when it updates.

**A free Apple ID only allows three apps.**
That limit is for apps you sideload. Games built by Ounce run inside Ounce, so they don't count.

## For developers

Ounce is a fork of nxnative that never changes nxnative's own files, so every update is a clean merge. Everything
of Ounce's lives under [`ounce/`](../ounce); its technical README explains the parts (the Rust tool bridge, the
embedded Python, the C# tools as iOS libraries, LiveContainer with Ounce's home screen, the universal host) and how
to build the app (`ounce/app/prepare.sh`, then `ounce/app/build_ipa.sh`). The workflow **ounce-ipa** builds the IPA
from any branch.

## Credits and licences

- [nxnative](https://github.com/seedds/nxnative) by seedds (MIT): the port pipeline Ounce runs.
- [NX2Apple](https://github.com/LNPANDY/NX2Apple) by LNPANDY, jhaizhou, seedds and contributors (MIT): Ounce's engine
  is nxnative with NX2Apple's engine patches ([`ounce/patches/nx2apple`](../ounce/patches/nx2apple), unchanged): BC
  textures on older GPUs, the in-game amiibo picker, cheat support, memory handling and more. The layouts Ounce accepts
  for mods follow NX2Apple's.
- [switch-cheats-db](https://github.com/HamletDuFromage/switch-cheats-db) by HamletDuFromage: the cheats Ounce loads.
- [LiveContainer](https://github.com/LiveContainer/LiveContainer) (AGPL-3.0): runs the games inside Ounce. Because
  the app includes it, **the Ounce app as a whole is licensed under the AGPL-3.0**.
- [isideload](https://crates.io/crates/isideload) (MIT) for the Apple ID sign-in, and
  [idevice](https://github.com/jkcoxson/idevice) (MIT) for the pairing and installing profiles.
- [EspressU](https://github.com/Amar-D3V/EspressU-Emu) (MPL-2.0), my other project, a Wii U emulator for iPhone
  and iPad. Ounce takes from it:
  - the home screen, [`ounce/home/OunceHomeScreen.swift`](../ounce/home/OunceHomeScreen.swift), ported from
    EspressU's library: the large title, the card to go on with the last game and the two-column grid upright, the
    carousel across, the blurred cover behind it, the floating glass bar, the search that slides in when you pull down
    and closes its keyboard when you tap elsewhere, favourites, the options menu, and the game controller input. This
    file stays MPL-2.0.
  - the way Ounce pairs with the iPhone it runs on (pairing as a host, the code shown in a notification, kept awake
    in the background), rebuilt for Ounce.
- The host's fonts are cut from Noto Sans and Nunito (OFL).
- CPython for iOS (PSF licence), LibHac, Ryujinx's shader translator and SPIRV-Cross, as nxnative uses them.

Ounce is not affiliated with Nintendo or Apple. Switch is a trademark of Nintendo.
