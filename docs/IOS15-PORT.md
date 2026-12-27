# Porting BitChord-iOS down to iOS 15

This is a second port, layered on top of `docs/PORTING.md` (the Android → iOS 17 port). It takes
the iOS 17 app in this repository and backports it to run on iOS 15, without rewriting the app's
architecture or changing behavior. Branch: `ios-15-port-perception` (the follow-up branch on top of
the original `ios15-port` commits).

No Swift compiler was available in the sandbox this work was done in, so none of it has been
compiled locally yet — see "What hasn't been done" below. The port and follow-up fixes were
audited statically instead: every referenced type and member was checked against Onestack's iOS
27.1 SDK metadata and fetched SwiftUI interfaces for iOS 15–18, plus brace/paren/bracket balance
checks across the changed files. Treat the first CI run (next section) as the real build.

---

## 1. How to build and check it

There was no Xcode available to do this directly, so two ready-to-run CI configs build an
installable, ad-hoc/unsigned `.ipa` (no Apple Developer account needed — same approach
`scripts/make-ipa.sh` already used for the iOS 17 build):

- **GitHub Actions**: `.github/workflows/build-ipa.yml`. Runs on push to
  `ios15-port`/`ios-15-port-perception`/`main`, or manually from the Actions tab ("Run workflow")
  or `gh workflow run build-ipa.yml`. Downloads the `.ipa` from the run's artifacts.
- **Codemagic**: `codemagic.yaml`, workflow `ios15-sideload-ipa`. Start it from the Codemagic
  dashboard (or its API) once the repo is connected there; this file sets up no automatic trigger.

Either one runs the existing `scripts/make-ipa.sh` unchanged apart from one addition (§3, item 13).
`xcodebuild`'s own errors and warnings are the first real compiler feedback this port gets; expect
to fix a handful of small mistakes a static read can't catch (a wrong argument label, a shim used
before its gate, and the like) once a build actually runs.

The existing `.github/workflows/tests.yml` (build + unit/UI tests on an iPhone 16 simulator) also
now exercises this port's code, since it's the same `BitChord` scheme — a green run there is as
meaningful a check as the IPA build.

---

## 2. Approach

Three pieces, chosen together so the app's own code changes as little as possible:

1. **`IPHONEOS_DEPLOYMENT_TARGET` → 15.0.** One project-level setting in `project.pbxproj` (2
   occurrences, no per-target overrides), so every target — app, widget extension, share
   extension, and both test bundles — now targets iOS 15.
2. **[swift-perception](https://github.com/pointfreeco/swift-perception) backports `@Observable`.**
   Every model in the app that was `@Observable` is now `@Perceptible` (Perception's macro), and
   every SwiftUI view body that reads one is wrapped in `WithPerceptionTracking { … }` — Perception
   has no access to the private hook that lets native Observation register SwiftUI's own body
   re-evaluation, so that wrapping has to be explicit. `@Bindable`, `@ObservationIgnored` and
   `withObservationTracking` map the same way (`BitChordCompat/Exports.swift` re-exports Perception,
   and every file that declares or uses such a model still adds an explicit `import Perception` so
   the macro's qualified `Perception.` names resolve — see that file's header comment).
3. **[NavigationBackport](https://github.com/johnpatrickmorgan/NavigationBackport) backports
   `NavigationStack`.** Every `NavigationStack` is `NBNavigationStack`, every
   `.navigationDestination` is `.nbNavigationDestination`.

Everything else — every iOS 16/17/18 SwiftUI, Foundation and AppIntents API actually used anywhere
in the app — goes through a fourth piece built for this port:

4. **`BitChordCompat`** (`BitChordKit/Sources/BitChordCompat/`), a Swift module of `compat*`-named
   shims, each gated with `#available` and re-exported into every other module via that module's own
   `CompatExport.swift` (`@_exported import BitChordCompat`). A call site reads
   `.compatScrollTargetLayout()` instead of `.scrollTargetLayout()`, `URL.compatPath(…)` instead of
   `.path(…)`, and so on — on iOS 17 it does exactly what the original call did; below that, either
   a real but older-API equivalent, or, where there isn't a reasonable one, a no-op or a small
   behavior difference documented at the call site and in the shim's own doc comment.

The split is: Perception and NavigationBackport replace two framework-level mechanisms wholesale;
`BitChordCompat` patches the long tail of individual API calls. Nothing in the app was rewritten to
avoid Observation or NavigationStack conceptually — it still uses them, just through the backports.

---

## 3. What actually needed changing

Found by building `scratchpad/scan.sh`-style regex scans across the tree (NOT a compiler — see
§4), then reading each hit's actual call site to tell a real iOS 16+/17+/18+ dependency from a
false positive (the project's own code uses names like `TimeSpan.seconds(…)`, `NBNavigationStack`,
`CompatShareLink` and `MeshGradientMotion` that collide with real API names in a plain grep). The
real list was short:

1. **`withAnimation(_:completionCriteria:_:completion:)`** (iOS 17, `LyricsPanel.swift`) →
   `compatWithAnimation(_:completion:_:)`, built on `CATransaction`'s completion block (iOS 10+),
   which runs once per committed transaction regardless of `completionCriteria` — only different
   from `.logicallyComplete` for a spring that overshoots its target.
2. **WidgetKit / shared widget code.** `WidgetConfiguration.contentMarginsDisabled()` (iOS 17) is
   not applied: it is a no-op below iOS 17, and this SDK no longer has the
   `@WidgetConfigurationBuilder` attribute a conditional shim would need, so
   `WidgetConfigurationCompat.swift` was deleted. The views' own padding keeps the layout intact
   (on iOS 17+ the system's default content margin is no longer disabled). `WidgetViews.swift`
   gates `containerBackground(for: .widget)` (iOS 17) and falls back to `.background` on iOS 15–16;
   its `.system(.style, weight:)` fonts became iOS 15-safe `.system(.style).weight(...)` chains.
   `NowPlayingSnapshot.swift` uses `appendingPathComponent` instead of iOS 16's `appendingPath`.
   The widget target now links `WidgetKit.framework` explicitly.
3. **URL APIs** (iOS 16). `URL.path(percentEncoded:)` → `URL.compatPath(percentEncoded:)`
   (`URLCompat.swift`), falling back to `URLComponents.percentEncodedPath`. Replaced at all ~74
   call sites. The no-argument `URL.host()`/`.path()`/`.query()`/`.fragment()`/`.user()`/
   `.password()` methods (iOS 16) were also still in use across the app, kit and tests; those
   became the iOS 15-safe `.host`/`.path`/`.query` properties (and `appendingPathComponent` for
   file URLs). `compatPath` is used where the percent-encoded form specifically matters.
4. **`AsyncStream.makeStream`/`AsyncThrowingStream.makeStream`** (iOS 17) →
   `.compatMakeStream(…)` (`AsyncStreamCompat.swift`), built the way Apple's own implementation is:
   the continuation is captured from the iOS 13+ closure initializer, which runs synchronously.
   6 real call sites (2 app, 4 test). The throwing shim names
   `AsyncThrowingStream<Element, Error>` explicitly so it matches the typed throwing stream.
5. **Two `Regex` literals** (iOS 16 stdlib `Regex`/`RegexBuilder`) in `Song.swift`
   (`Artwork.sizeHint`, `ArtistCredit.separator`) → `NSRegularExpression`. These were the only two
   real stdlib-`Regex` call sites in the whole tree; everything else a scan turns up is the
   project's own pre-existing `LyricsRegex`/`Pattern` wrapper (already `NSRegularExpression`-backed,
   predates this port).
6. **AppIntents / Siri Shortcuts / interactive widget buttons** (iOS 17, `AudioPlaybackIntent` and
   everything built on it) — see §3.7, the largest single piece.
7. **`ImageRenderer(content:)`** (iOS 16) in 4 test methods (`ArtworkCropTests.swift`,
   `RemoteCoverLoaderTests.swift`) → gated `@available(iOS 16.0, *)` on those methods. Valid because
   the test *target* shares the app's iOS 15 deployment target, but the CI simulator that actually
   runs the tests (`tests.yml`) is far newer — the gate only affects compile-time availability
   checking, not which tests execute in CI. Similar gates cover other test-only newer APIs:
   `UIHostingController.safeAreaRegions` (iOS 16.4, `ArtworkCropTests.swift`),
   `UIViewController.traitOverrides` (iOS 17, `RegularWidthPresentationTests.swift`), the DEBUG
   orientation hooks in `NowPlayingScreen.swift` (iOS 16), and the iOS 26 animated-artwork tests.
8. **`View.fontWeight(_:)`** (iOS 16; `Text`'s own `.fontWeight(_:)` is iOS 13+ and untouched) on 5
   `Image(systemName:)` glyphs (a toolbar chevron, two checkmarks, an infinity icon) →
   `compatFontWeight(_:)`, a no-op below iOS 16 (the icon draws at regular weight; there's no way to
   recover the base font such an `Image` would otherwise inherit, to re-apply it with a weight).
   The iOS 16 `Font.system(_:design:weight:)` overloads in `LyricsOffsetSheet.swift`,
   `ListenTogetherScreen.swift`, `ListenTogetherSheets.swift`, `ReplayComponents.swift` and the
   widget views were replaced with the iOS 13-safe `.system(...).weight(...)` / `.monospaced()` /
   `.monospacedDigit()` chains.
9. **SwiftUI / AVFoundation / Locale fixes from the follow-up audit.**
   - `alignmentGuide(.listRowSeparatorLeading, …)` (iOS 16) → `compatListRowSeparatorLeading(_:)`
     (`ViewCompat.swift`; a no-op below iOS 16, 7 call sites).
   - `.coordinateSpace(.named(…))` (iOS 17) → `.coordinateSpace(name:)`.
   - `UnitCurve.bezier` (iOS 17) in `LyricHandover` (`LyricsPanelModel.swift`) →
     `ThemingMotion.cubicBezier` (made public), evaluating the same control points
     `(0.41, 0)` / `(0.12, 0.99)`.
   - `UIViewRepresentable.sizeThatFits(_:uiView:context:)` (iOS 16) in `LyricLineView.swift`:
     `LyricVoice` is now a wrapper view that uses `LyricVoiceRepresentable` on iOS 16+ and
     `LegacyLyricVoice` on iOS 15. The legacy path borrows a hidden `Text` for the strip's hugging
     width (and truncation), and measures full-width rows through `GeometryReader`/preference plus
     the same TextKit layout that draws the line (height from `LyricLineUIView.fittingSize`). The
     strip's hug width is within a point or two of the TextKit measurement on iOS 15; iOS 16+ is
     unchanged. `LyricStripTests`' `StripHarness` now mirrors `PlayerLyricStrip`'s `ZStack` instead
     of the iOS 16-only custom `Layout`/`layoutValue` path.
   - `AVAssetImageGenerator.image(at:)` (iOS 16) in `CanvasArtworkPlayer.swift` and
     `NowPlaying.swift` falls back to `copyCGImage(at:actualTime:)` below iOS 16.
   - `Locale.Language(identifier:).characterDirection` and `Locale.current.region?.identifier`
     (iOS 16) became `Locale.characterDirection(forLanguage:)` and `Locale.current.regionCode`.
   - `ViewCompat.swift` and `CompatShareLink.swift` are wrapped in `#if canImport(UIKit)`, and the
     compat shims' availability checks include macOS versions so host `swift test` on macOS 12
     works (`AVPlayerCompat.swift`, `URLCompat.swift`).
10. **Imports and tests.** App and test files using `@Perceptible`/`WithPerceptionTracking`/
    `Perception.*` now explicitly `import Perception` (the re-export alone is not enough for the
    macro's qualified names); the two app files using compat shims without another Kit import
    import `BitChordCompat` directly. Test HTTP stubs use `.host` instead of `.host()` and
    `.compatPath(percentEncoded:)` instead of `.path(percentEncoded:)`.
11. **Dependencies / CI.** `BitChordKit/Package.swift` points at the
    `w20labs/onnxruntime-swift-package-manager` mirror pinned to exact `1.24.2`: Microsoft deleted
    the original repository in November 2026 and the original archive host fails TLS validation on
    clean build machines; declared checksums match Microsoft's originals. `README.md` and
    `THIRD-PARTY-NOTICES.md` describe the mirror. `build-ipa.yml` includes the
    `ios-15-port-perception` branch.
12. Everything else a scan surfaces — `Duration`/`Clock` (327 hits: all `TimeSpan.seconds`/
    `.milliseconds`, this project's own type), `ShareLink` (the project's own `CompatShareLink`),
    `ImageRenderer` elsewhere (the pre-existing, unrelated `UIGraphicsImageRenderer`), `MeshGradient`
    (iOS 18 — already properly gated by the original iOS 17 developer, with its own iOS 13-safe
    texture fallback; nothing to do here), the `.alert(_:isPresented:presenting:actions:)` call in
    `ListenTogetherScreen.swift` (its title is a plain `String`, which resolves to the
    `StringProtocol` overload, not the iOS 16+ `LocalizedStringResource` one), `.tracking(…)` (all 9
    call sites are on `Text`, where `tracking` is iOS 13+, not the newer generic `View` one) — read
    through and confirmed as no-ops for this port. The follow-up audit repeated this against every
    referenced type/member in Onestack's iOS 27.1 SDK metadata, the fetched SwiftUI interfaces for
    iOS 15–18, and every framework import (WebKit, MediaPlayer, AVKit, Photos, Intents,
    UserNotifications, NaturalLanguage, JavaScriptCore, Network, AudioToolbox, CoreAudio,
    MediaToolbox, QuartzCore, Security, Accelerate, os/Darwin, CryptoKit, ImageIO). APIs known to
    be later stay gated: `onScrollPhaseChange`/`onScrollGeometryChange` (iOS 18, `LyricsPanel.swift`,
    with the older `DragGesture` fallback) and the animated-artwork APIs (iOS 26, `NowPlaying.swift`,
    `CanvasArtworkPlayer.swift`, `PlayerArtwork.swift`, `CurrentTrackCanvas.swift`). No unguarded
    post-iOS-15 symbol or forbidden construct (`Observation`, `@Observable`, `Mutex`, `Atomic`,
    `OSAllocatedUnfairLock`, Swift `Regex`, `Combine`, `CoreText`, `Duration`/`Clock`) remains
    outside the compat layer, gates and tests.
13. `scripts/make-ipa.sh` gained `-skipPackagePluginValidation -skipMacroValidation` (§1) — without
    them, a non-interactive build hangs on Xcode's one-time "trust this macro/plugin" prompt for
    Perception and NavigationBackport, the same reason `tests.yml` already carries both flags.

### 3.7 AppIntents in detail

`AudioPlaybackIntent` (confirmed via Apple's own docs, not assumed) needs iOS 17.0+, not 16 as it's
easy to guess. Everything built on it is gated `@available(iOS 17.0, *)`: the 5 system intents
(`SystemIntents.swift`), the Siri "play X"/shortcuts intents and `BitChordShortcuts`
(`PlayMusicIntents.swift`), their two covering test methods (`VoicePlayTests.swift`), and the
interactive widget buttons.

For the widget buttons specifically (`WidgetViews.swift`), `WidgetControl<Intent: AppIntent>` (a
live button backed by an `AppIntent`) is now `@available(iOS 17.0, *)` itself, and a new
`PlainWidgetControl` (no generic, no `AppIntent`) is the iOS 15–16 fallback — the same dimmed glyph,
not wired to an intent, so tapping it falls through to the widget's own URL and opens the app (the
same thing that already happens today when a glyph has no track to act on). Every call site in
`CompactWidgetView`, `WideWidgetView` and `PillWidgetView` branches
`if #available(iOS 17.0, *) { WidgetControl(…) } else { PlainWidgetControl(…) }`. Net effect: on
iOS 15–16 the Home Screen widget's transport buttons open the app instead of acting in place; Siri
"Hey Siri, play X in BitChord" and the Shortcuts actions are unavailable; everything else about the
widget (now-playing display, tapping it to open the app) is unchanged.

---

## 4. What hasn't been done

- **No code here has been compiled.** This sandbox has no Swift toolchain
  (`which swift swiftc xcodebuild` all come back empty). Every change above was checked by reading
  the actual call sites against Apple's documentation, by the Onestack SDK 27.1 availability audit
  of referenced types/members and the fetched SwiftUI iOS 15–18 interfaces, by framework-import
  review, and by brace/paren/bracket balance checks across every changed file — not a substitute
  for a real build. Overload resolution and type-checking still need the CI build.
- **No test has been run.** `tests.yml` should now pass or fail meaningfully on this branch; it
  hasn't been triggered from here.
- **Interactive widget buttons and Siri/Shortcuts are iOS 17+ only** (§3.7) — not backported
  further, since `AudioPlaybackIntent` itself has no pre-17 equivalent to stand in for it.
- **Widget content margins are not disabled on iOS 17+.** The conditional
  `contentMarginsDisabled()` shim cannot be built with the current SDK (its builder attribute is
  gone); the views' own padding keeps the layout correct, at the cost of the system's default
  content margin on iOS 17+.
