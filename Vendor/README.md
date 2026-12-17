# Vendored packages

## onnxruntime-swift-package-manager

Microsoft removed `https://github.com/microsoft/onnxruntime-swift-package-manager` in November 2026. `BitChordKit/Package.swift` uses this copy by path instead.

- Version: 1.24.2, upstream commit `b7fb7f7dea8a2469e6335d95a61b8f36d0dc83b2` (the revision pinned in `BitChordKit/Package.resolved` before the copy).
- How the copy was made: every file tracked at that commit, taken unmodified from a Swift Package Manager checkout of it. Upstream CI and pipeline configuration (`.github/`, `.pipelines/`, `.config/`, `.gitignore`) was left out. One change since: the two download URLs in `Package.swift` (below).
- Licence: MIT, in `onnxruntime-swift-package-manager/LICENSE`.
- The prebuilt libraries (`pod-archive-onnxruntime-c-1.24.2.zip`, `pod-archive-onnxruntime-extensions-c-0.13.0.zip`) came from `download.onnxruntime.ai` until December 2026, when that host began serving a certificate for `*.azureedge.net` and every download failed. They are now fetched from the identical files on the FutureWorkshops mirror's 1.24.3 release. The checksums in `Package.swift` are Microsoft's originals and are unchanged, and Swift Package Manager refuses any file that doesn't match them, so the mirror can't substitute different binaries.
- Checksum of the tree: `df8e1c58d9afc2c83168f05d8096eb4b2ff5f907f747d0a9035f03d3cd4acd1b` (`8c51a8232793a153e9ac6f7ad5c30ec8dbce144491b7b6d19449b11215e0f70d` before the URL change). To check it, run this from `Vendor/onnxruntime-swift-package-manager`:

  ```sh
  find . -type f | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256
  ```

Upstream files are not otherwise edited here: tests, scripts and docs inside the copy are as Microsoft published them. Fixes belong upstream.
