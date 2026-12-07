# JIT enabler

`enabler/` holds Ounce's JIT enabler: it attaches a debugger to the app through StikJIT so that iOS allows executable memory the app writes itself.

| File | What it does |
|---|---|
| `App/StikJITCoordinator.swift` | pairing file, enabling JIT through the helper extension, TXM state, launch flow and its overlay |
| `App/JITSettings.swift`, `App/JITOverview.swift`, `App/OunceJITPanel.swift` | settings and the JIT status panel |
| `App/DevicePairing.swift`, `App/DevicePairingHost.{h,m}` | pairing with the device to obtain the pairing file |
| `App/DeviceConnection.swift` | network state (the helper needs the local VPN / Wi-Fi) |
| `StikJITHelper/` | the app extension that attaches the debugger through StikJIT |
| `excerpts/CemuBridge_jit.mm` | TXM detection, `DUAL_MAPPED_JIT` / `HAS_TXM` environment, `CS_DEBUGGED` check and the JIT probe |
| `excerpts/PPCRecompiler_dualmap.cpp` | dual-mapped JIT memory (RX mapping plus a writable `vm_remap` alias), the TXM `brk` handshake and the JIT arena |
| `ci/build-stikjit.sh` | builds `StikJIT.xcframework` and `libidevice_ffi.a` from source into `enabler/dependencies/` (not committed) |
| `*.entitlements` | the entitlements the JIT needs, as the reference for the app's |

The excerpts do not compile on their own yet (they call the `cemu_bridge_*` / `cemuLog_log` helpers); the Ounce app wraps them.

Licences: these files and StikJIT are MPL-2.0 (file-level: they keep their headers inside the MIT repository); idevice is MIT.
