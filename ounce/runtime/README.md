# Ounce runtime

Code linked into a game's executable next to nxnative's host, so the IPA Ounce builds on the iPhone runs.

## `OunceMetalSource.m`

No open-source compiler emits Apple's AIR, and a `.metallib` serialized on the iPhone loads only as a dynamic
library, whose functions Metal refuses. So the bridge's `metal` and `metallib` (`ounce/bridge/src/applets/metal.rs`)
keep each shader as MSL source in an Ounce source container, which to nxnative's build scripts is an ordinary
`.air` / `.metallib`. This file wraps `-[MTLDevice newLibraryWithData:error:]` and `-newLibraryWithURL:error:`:
a container is compiled with the device's own Metal compiler (with the offline compile's language version, math
mode and invariance); anything else goes to Metal unchanged. `ounce_metal_source_stats()` reports how many
containers were compiled and how long that took.

The runtime logs to the host's log (stderr): every container that does not compile, and the running count at
1, 2, 4, 8, ... libraries. Cadence of Hyrule on an iPhone 15 Pro: about 0.25 s a library at the first start,
about 1 ms at the next (the system's shader cache).

Known difference: the runtime compiler has no `-fwrapv`, which nxnative asks for so that signed integer overflow
wraps. The runtime logs once when a shader asked for it.

## Tests

- `tests/run_mac.sh <ounce-tool>`: builds containers with the bridge as nxnative calls it, loads them through both
  methods, runs the kernel on the GPU, and checks that a real metallib still loads.
- On the iPhone: step [5] of the shader test in `ounce/app` loads `Resources/container_test.metallib`
  (regenerated with `ounce/app/make_test_container.sh <ounce-tool>`).
