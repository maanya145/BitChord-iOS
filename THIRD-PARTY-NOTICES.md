# BitChord for iOS credits and third-party notices

BitChord for iOS is licensed under the [GNU General Public License v3.0](LICENSE). Individual components retain the licences and copyright notices identified below and in their source files.

## Contributed iOS features

- **K Karthik (K007-K)** wrote the features taken from the [K007-K fork](https://github.com/K007-K/BitChord), including widgets, Replay, karaoke and integrations. Copyright © 2026 Karthik (K007-K) for those contributions.
- **Pradeep Naru (pradeep-git-dev)** contributed the animated artwork storefront fallback and related tests.

A licence is given only where a licence file or a licence statement was found. Where none was found, the entry says "licence not confirmed".

## BitChord for Android

- Project: [BitChord](https://github.com/kushagrasinghx/BitChord) by Kushagra Singh.
- Licence: GPL-3.0 (the upstream `LICENSE` file).
- Used in: the whole app. Most Swift files name the Android file they port in their header, with paths relative to `app/src/main/java/com/music/bitchord/` in the upstream repository. Files that carry a licence header name Kushagra Singh as the copyright holder of the BitChord adaptation.

## Code in this repository

### Orchard

- Project: [Orchard](https://github.com/SFG5453/Orchard) by SFG545, ported to BitChord for Android and from there to iOS.
- Licence: AGPL-3.0-or-later, as stated in each file's header. The full text is in [LICENSES/AGPL-3.0.txt](LICENSES/AGPL-3.0.txt). The headers state that these files are combined into BitChord, a GPL-3.0-or-later work, under section 13 of the AGPL-3.0, and that each file remains governed by the AGPL-3.0.
- Files: every file whose header says "Orchard's original source is licensed under the GNU Affero General Public License". There are 15:
  - `BitChordKit/Sources/AutomixAnalyzer/` (all 11 files): `automix_analyzer_bridge.cpp`, `include/AutomixAnalyzer.h`, and `analyzer/audio_analysis.cpp`, `audio_analysis.h`, `mel_spectrogram.cpp`, `mel_spectrogram.h`, `resampler.cpp`, `resampler.h`, `tempo_analysis.cpp`, `vocal_spectrogram.cpp`, `vocal_spectrogram.h`.
  - `BitChordKit/Sources/Automix/`: `BeatTracker.swift`, `NativeAnalyzer.swift`, `TrackAnalysis.swift`, `VocalTracker.swift`.
- Also credited: `AutomixAudioDecoder.swift` and `TrackAnalyzer.swift` in `BitChordKit/Sources/Automix/` say they are modelled on Orchard's `AudioDecoder` and `TrackAnalyzer`. Their headers license them under GPL-3.0-or-later.

### Beat This! front end

- Projects: [Beat This!](https://github.com/CPJKU/beat_this) by CPJKU, and [beat_this_cpp](https://github.com/mosynthkey/beat_this_cpp) by mosynthkey.
- Licence: [MIT](LICENSES/MIT.txt) for both. Copyright © 2024 Institute of Computational Perception, JKU Linz, Austria (Beat This!) and © 2025 Masaki Ono / Melissa Audio (beat_this_cpp).
- Used in: `BitChordKit/Sources/AutomixAnalyzer/analyzer/mel_spectrogram.{h,cpp}`, whose log-mel front end follows `LogMelSpect` from Beat This! and its C++ port.

### Open-Unmix front end

- Project: [Open-Unmix](https://github.com/sigsep/open-unmix-pytorch) by Inria and SigSep.
- Licence: [MIT](LICENSES/MIT.txt). Copyright © 2019 Inria (Fabian-Robert Stöter, Antoine Liutkus).
- Used in: `BitChordKit/Sources/AutomixAnalyzer/analyzer/vocal_spectrogram.{h,cpp}`, whose STFT front end follows Open-Unmix's `TorchSTFT`.

## Models in this repository

Both bundled files are identical to the [Android v1.12 assets](https://github.com/TeamBitChord/BitChord/tree/v1.12/app/src/main/assets).

**Beat This! beat and downbeat tracker, int8**

- File: `BitChordKit/Sources/Automix/Models/beat_this_final0_q8.onnx`
- Origin: CPJKU ([beat_this](https://github.com/CPJKU/beat_this))
- Licence: [MIT](LICENSES/MIT.txt) for the upstream code and published weights.

**Open-Unmix UMX-HQ "vocals" target, int8**

- File: `BitChordKit/Sources/Automix/Models/vocals_umxhq_int8.onnx`
- Origin: Inria and SigSep ([open-unmix-pytorch](https://github.com/sigsep/open-unmix-pytorch))
- Licence: [MIT](LICENSES/MIT.txt) for the [published UMX-HQ weights](https://zenodo.org/records/3267291).

Who converted the models to int8 ONNX is not recorded in either repository.

## Swift package dependencies

Resolved versions are pinned in `BitChordKit/Package.resolved`.

### AMSMB2

- Project: [AMSMB2](https://github.com/amosavian/AMSMB2) 4.0.3 by amosavian.
- Licence: [LGPL-2.1](LICENSES/LGPL-2.1.txt) for the framework and its use. The [Swift sources](LICENSES/MIT.txt) are MIT-licensed by Mousavian. The dynamically loaded AMSMB2 framework statically links libsmb2.
- Used in: `NetworkLibrary`, for SMB shares.

### libsmb2

- Project: libsmb2 by Ronnie Sahlberg and contributors, bundled inside AMSMB2 (`Dependencies/libsmb2`). Copyright © Ronnie Sahlberg, Brian Dodge, André Guilherme, Primary Data Inc. and other contributors.
- Licence: LGPL-2.1-or-later for the library (`lib` and `include`), per its `COPYING` file. Its `examples` directory is BSD-2-Clause and is not used.
- Used in: through AMSMB2.

The library includes the RSA Data Security, Inc. MD4 Message-Digest Algorithm. See the [original notices](LICENSES/MD4.txt).

You may modify the libraries and debug those modifications. To rebuild against a modified version, obtain the [AMSMB2 4.0.3 sources including libsmb2](https://github.com/amosavian/AMSMB2/tree/1726aaaf7adf63d7d1d2a0c5d1b0e635028215c0), make your changes, point the AMSMB2 dependency in `BitChordKit/Package.swift` to your local checkout, and rebuild the app from the matching release tag.

### ONNX Runtime

- Project: onnxruntime-swift-package-manager 1.24.2 by Microsoft (revision `b7fb7f7d`), which downloads the prebuilt ONNX Runtime C library (`pod-archive-onnxruntime-c-1.24.2.zip`). Microsoft removed its GitHub repository in November 2026, so a copy of the package is kept in `Vendor/onnxruntime-swift-package-manager`. The copy is unmodified except for its two download URLs, which now point at the identical files on the FutureWorkshops mirror because download.onnxruntime.ai stopped serving them; Microsoft's checksums are unchanged. `Vendor/README.md` records the upstream commit, how the copy was made and a checksum of the tree.
- Licence: MIT (the package's `LICENSE` file and the `LICENSE` file inside the binary archive).
- Used in: `Automix`, to run the two models above.

Karaoke uses the SCNet model from the Android BitChord v1.11.1 release, based on the demixr/scnet-executorch v0.1.2 export. The app downloads these weights separately on request.

```
MIT License

Copyright (c) Microsoft Corporation

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Code whose logic is ported or followed

The Swift code follows these projects, usually through the Android app. The AndroidX ports retain the original Android Open Source Project attribution and [Apache License 2.0](LICENSES/Apache-2.0.txt).

**[NewPipe Extractor](https://github.com/TeamNewPipe/NewPipeExtractor) by TeamNewPipe**

- Licence: GPL-3.0-or-later, as stated in the file BitChord for Android vendors from it (`org/schabi/newpipe/extractor/utils/Utils.java`, from v0.26.3)
- Used in: `BitChordKit/Sources/StreamResolution/` (`StreamCipherSolver.swift`, `StreamClientProfile.swift`, `StreamPlayerClient.swift`, `InnerTubeStreamExtractor.swift`, `PlayerResponse.swift`)
- Client requests, user agents and the signature and `n` solving follow NewPipe.

**[InnerTubeX](https://github.com/MetrolistGroup/innertubex) by MetrolistGroup**

- Licence: GPL-3.0
- Used in: `BitChordKit/Sources/StreamResolution/` (`InnerTubeStreamExtractor.swift` ports `InnerTubeXResolver`; `StreamClientProfile.swift`, `StreamPlayerClient.swift`, `StreamURLProbe.swift`), `BitChordKit/Sources/AudioCache/HTTPAudioSource.swift`
- The client catalogue and range limits follow InnerTubeX, which the Android app uses (v0.7.0).

**[zemer-cipher](https://github.com/ZemerTeam/zemer-cipher) by ZemerTeam**

- Licence: GPL-3.0, as stated in the comment in `PlayerScriptConfig.swift`
- Used in: `BitChordKit/Sources/StreamResolution/Cipher/` (`PlayerScriptConfig.swift`, `StreamCipherSolver.swift`, `PlayerScriptRuntime.swift`)
- The config model is a port of zemer-cipher's. At run time the app downloads zemer-cipher's `player_configs.json` from its GitHub repository.

**[Kizzy](https://github.com/dead8309/Kizzy) by yzziK (Vaibhav), vendored in BitChord for Android under `com/my/kizzy`**

- Licence: GPL-3.0, as published in the Kizzy repository
- Used in: `BitChordKit/Sources/Integrations/` (`DiscordGatewaySocket.swift`, `DiscordGatewayPayloads.swift`, `DiscordAccountService.swift`)
- The Discord gateway client ports Kizzy's RPC code.

**AndroidX Core `ColorUtils` (Android Open Source Project)**

- Licence: Apache-2.0
- Used in: `BitChordKit/Sources/Theming/ColorUtilsPort.swift`
- A line-for-line port of the colour functions the Android code uses.

**AndroidX Palette (Android Open Source Project)**

- Licence: Apache-2.0
- Used in: `BitChordKit/Sources/Theming/ColorCutQuantizer.swift`, `SwatchPalette.swift`
- Ports of `ColorCutQuantizer`, `Palette.Swatch`, `Target` and `Palette.Filter`.

**[am-lyrics](https://github.com/binimum/am-lyrics) by binimum**

- Licence: MPL-2.0
- Used in: `App/BitChord/Features/Lyrics/`
- The Android project credits am-lyrics for its Apple-style lyrics animation, which the iOS lyrics view ports from Android.

## Other bundled content

- BotGuard client page: `BitChordKit/Sources/StreamResolution/PoToken/PoTokenPage.swift` embeds the page from Android v1.7 (`app/src/main/assets/po_token.html`). Its comments reference BgUtils by LuanRT. The page has no separate licence statement, so its independent origin and licence remain unconfirmed.
- Test fixtures: the `Fixtures/` folders under `BitChordKit/Tests/` and `App/BitChordTests/` hold responses recorded from the services the app talks to, for offline tests. They include a compressed copy of YouTube's player script (`BitChordKit/Tests/StreamResolutionTests/Fixtures/player_ias_*.js.deflate`), lyrics provider responses that contain song lyrics (`BitChordKit/Tests/LyricsTests/Fixtures/`), two album cover images (`BitChordKit/Tests/ThemingTests/Fixtures/*.jpg`) and YouTube Music page and API responses. These remain the property of their owners and are not covered by this repository's licence.
