# ONNX Runtime (Automix models)

## Status

ONNX Runtime is **not linked** in this build. BitChordKit used to depend on
`https://github.com/microsoft/onnxruntime-swift-package-manager` (1.24.2, revision
`b7fb7f7dea8a2469e6335d95a61b8f36d0dc83b2`), which was removed from GitHub in November 2026. A fresh
checkout could no longer resolve its packages, so the dependency was taken out of
`BitChordKit/Package.swift` and `Package.resolved` (commit `2d227f4`).

Without it Automix still runs. `AutomixModelSession` answers nil for every model step
(`#if canImport(OnnxRuntimeBindings)`), so there is no beat grid or vocal curve from the two models, and
transitions are planned from the native analyzer alone. The two tests that run the shipped models
(`BeatTrackerTests.testTheShippedModelTracksADrumKit`, `VocalTrackerTests.testTheShippedModelHearsWhenTheVoiceIsThere`)
are skipped while the runtime is absent.

## Is there a source again?

```
scripts/check-onnxruntime.sh                 # the original address
scripts/check-onnxruntime.sh <git URL>       # a mirror or a new home
```

It says whether the address answers and whether tag `1.24.2` is still the revision this project was built
against. Check it now and then; nothing else watches for the package coming back.

## Linking it again

`Package.swift` links the package when `BITCHORD_ONNXRUNTIME` names it, so nothing in the code has to change:

```
# a git URL (resolved at exactly 1.24.2)
BITCHORD_ONNXRUNTIME=https://github.com/<owner>/onnxruntime-swift-package-manager scripts/sim-test.sh
# or a local checkout
BITCHORD_ONNXRUNTIME=$HOME/src/onnxruntime-swift-package-manager scripts/sim-test.sh
```

- The repository (or the local folder) must be named `onnxruntime-swift-package-manager`: the product is looked up by that package name.
- The variable has to reach the process that evaluates the manifest. From a terminal it does. Xcode opened from the Dock does not see it; start Xcode from the same shell (`open -a Xcode`) or use the scripts.
- Once the original, or a source you trust, is the answer for good, replace the switch with a plain dependency: add `.package(url: "<url>", exact: "1.24.2")` back under `dependencies` and `.product(name: "onnxruntime", package: "onnxruntime-swift-package-manager")` on `Automix`. The simplest way is `git revert 2d227f4` and then change the address.

## What to check before trusting a copy

This package is code and a prebuilt binary that ship inside the app.

1. **The source is the original.** Tag `1.24.2` must point at `b7fb7f7dea8a2469e6335d95a61b8f36d0dc83b2`. A git revision covers every file and the whole history, so a copy that matches it has the original `Package.swift`. `scripts/check-onnxruntime.sh` compares it. A copy that changes the binaries' address has a different revision; read that diff yourself.
2. **The binary is the original.** `Package.swift` of that revision declares the binary archives with a SHA-256 checksum, and SwiftPM refuses an archive that does not match. If a copy re-hosts the archives and also rewrote the checksums, nothing protects you: compute the checksum of the archive (`swift package compute-checksum <zip>`) and compare it with the original's published value.
3. **After linking:** the two skipped tests must now run and pass, and the licence entry in `THIRD-PARTY-NOTICES.md` and the line in `README.md` should say it is linked again.

The pin that was removed from `Package.resolved`, to restore verbatim when the original returns:

```json
{
  "identity" : "onnxruntime-swift-package-manager",
  "kind" : "remoteSourceControl",
  "location" : "https://github.com/microsoft/onnxruntime-swift-package-manager",
  "state" : {
    "revision" : "b7fb7f7dea8a2469e6335d95a61b8f36d0dc83b2",
    "version" : "1.24.2"
  }
}
```
