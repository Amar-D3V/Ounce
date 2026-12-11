# Patches to nxnative's engine

Ounce does not edit nxnative's files (zero-touch upstream). Its engine, the host every game runs in and the build
scripts the app carries, is nxnative plus the patches here, applied to a copy (`ounce/tools/engine.sh`), never to the
checkout.

## nx2apple/

The engine patches of [NX2Apple](https://github.com/LNPANDY/NX2Apple) (MIT, © seedds, jhaizhou, LNPANDY and NX2Apple
contributors; `nx2apple/LICENSE`), unchanged, applied in the order of `nx2apple/series` with `git am -3`. Taken from
NX2Apple at 1e09b00a8f1f; they apply to nxnative at 12809b7d0fa1 (NX2Apple's `.upstream-ref`), which Ounce's upstream merge
must match. Among them: GPU BC→ASTC transcoding and BC CPU decoding (GPUs without BC textures), the in-game amiibo
picker, iOS cheat trampolines, host teardown, memory-pressure handling and the build seeds. `NX2APPLE-README.md` is their
own description of the queue.

To take a newer NX2Apple: copy its `patches/` here, merge nxnative at its `.upstream-ref` (the same steps as
`ounce/tools/sync_upstream.sh`, with that commit), check that `ounce/tools/engine.sh` still applies the series, and that
`ounce/tools/test_rebuild_from_app.py <engine>` passes (games are built again from their installed apps).
