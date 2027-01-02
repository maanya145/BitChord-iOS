import Automix
import BitChordCore
import Foundation
import Playback
import PlaybackPolicy
import UIKit

// What the player says about the stream: stats for nerds (PlayerControls.kt's PlayerNerdStatsOverlay and
// `NerdStats.Snapshot.describe`), the quality badge between the timestamps (`LosslessOrStats`), the
// output's name under the transport (AudioOutput.kt's `outputLabel`) and the audio pipeline's rows
// in the app's language. The decisions themselves live in PlaybackPolicy; this is the wording.

// MARK: - Stats for nerds

enum PlayerNerdStatsText {
    /// The measured stream as PlaybackPolicy's snapshot, or nil until the decoder has reported on
    /// *this* item — the previous track's figures never describe the new one.
    ///
    /// - Parameters:
    ///   - stats: what the engine measured (`PlayerController.stats`).
    ///   - stream: the resolved stream behind the playing item, for what its source claimed.
    ///   - itemID: the playing item's engine id, rendition tag included (`PlayerQuality.playingItemID`).
    ///   - sourceOnDisk: who supplied a copy played off the disk with nothing resolved
    ///     (`PlayerController.sourceOnDisk`), named when there is no stream to name.
    static func snapshot(stats: PlaybackStats?, stream: ResolvedStream?, itemID: String?, sourceOnDisk: String? = nil) -> NerdStats.Snapshot? {
        guard let stats, stats.itemID == itemID else { return nil }
        return NerdStats.Snapshot(
            mimeType: mimeType(forCodec: stats.codec),
            bitrateKbps: stats.bitrateKbps,
            sampleRateHz: stats.sampleRateHz,
            channels: stats.channels,
            bitDepth: stats.bitDepth,
            claimed: stats.declared ?? stream?.format,
            sourceName: stream.map(sourceName(of:)) ?? sourceOnDisk
        )
    }

    /// The engine names codecs as the container does (`aac`, `ec-3`); PlaybackPolicy decides on
    /// MIME types, as Android's decoder reported them.
    static func mimeType(forCodec codec: String?) -> String? {
        guard let codec = codec?.lowercased(), !codec.isEmpty else { return nil }
        switch codec {
        case "aac": return "audio/mp4a-latm"
        case "flac": return "audio/flac"
        case "alac": return "audio/alac"
        case "mp3": return "audio/mpeg"
        case "opus": return "audio/opus"
        case "lpcm": return "audio/raw"
        case "ec-3", "eac3": return "audio/eac3"
        case "eac3-joc", "ec3-joc": return "audio/eac3-joc"
        case "ac-3": return "audio/ac3"
        default: return "audio/\(codec)"
        }
    }

    /// Who supplied the stream, as the pipeline's Source row names it.
    static func sourceName(of stream: ResolvedStream) -> String {
        switch stream.origin {
        case .youtube: return "YouTube"
        case .jioSaavn: return "JioSaavn"
        case .addon, .module: return stream.sourceConfigId ?? stream.origin.rawValue
        case .local: return "Local Storage"
        case .networkShare: return stream.url.host() ?? "Network"
        }
    }

    /// "FLAC · 24-bit · 96.0 kHz · 4608 kbps · Stereo" — whichever of those the player has actually
    /// reported. A figure it hasn't is dropped rather than filled in, so a short line means little
    /// was known, never that something was invented. A stream that arrived worse than its source
    /// promised says so.
    static func line(_ snapshot: NerdStats.Snapshot?) -> String? {
        guard let snapshot else { return nil }
        var parts: [String] = []
        if let codec = NerdStats.codecLabel(snapshot.mimeType) { parts.append(codec) }
        if let bitDepth = snapshot.bitDepth { parts.append(L10n.bitDepth(bitDepth)) }
        if let rate = snapshot.sampleRateHz {
            parts.append(String(format: "%.1f kHz", locale: Locale(identifier: "en_US_POSIX"), Double(rate) / 1_000))
        }
        if let kbps = snapshot.bitrateKbps { parts.append("\(kbps) kbps") }
        if let channels = snapshot.channels {
            switch channels {
            case 1: parts.append(L10n.mono)
            case 2: parts.append(L10n.stereo)
            default: parts.append(L10n.channelCount(channels))
            }
        }
        if snapshot.downgraded { parts.append(L10n.downgradedFrom(snapshot.claimed?.summary ?? "")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Automix

    /// One song of the pair, as the analyzer has it.
    struct AutomixSong {
        var state: AutomixAnalysisState
        var analysis: TrackAnalysis
    }

    /// The dimmer second line, about the app rather than the audio: what Automix is doing.
    /// Only for while Automix is on — otherwise it would report on analysis nothing is going to use.
    @MainActor
    static func automixLine(player: PlayerController, inParty: Bool, song: Song) -> String {
        // On repeat-one the engine's next is this song again; what is measured is the one after the loop.
        let upcoming = player.engine.upcomingItem
        let loops = upcoming != nil && upcoming?.id == player.engine.currentItem?.id
        let next = loops ? player.queue.state.upcoming.first : upcoming?.song
        // Asking for the analyzer makes one, and its models with it: until the planner has, nothing
        // is measured.
        let analyzer = player.automix.flatMap { $0.hasAnalyzer ? $0.analyzer : nil }
        func side(_ song: Song) -> AutomixSong {
            AutomixSong(
                state: analyzer?.state(of: song.videoId) ?? .waiting,
                analysis: analyzer?.analysis(for: song.videoId) ?? TrackAnalysis(trackId: song.videoId)
            )
        }
        // A plan can still move until the scrubber marks it; a gapless join has no mark to wait for.
        let pair = player.automixPair.flatMap { $0.nextId == upcoming?.song?.videoId ? $0 : nil }
        let settled = player.transitionWindow != nil || pair?.plan.style.id == .seam
        return automixLine(
            inParty: inParty, karaokeOn: player.karaoke != nil, song: song, deviceIsHot: TrackAnalyzer.deviceIsHot,
            current: side(song), next: next.map(side), nextIsVideo: next.map { $0.isVideoOrigin || $0.isVideo } ?? false,
            plan: settled ? pair?.plan : nil, position: player.position
        )
    }

    /// What stops Automix, the broadest rule first; then the mix that is coming; then how far each
    /// song's analysis is.
    static func automixLine(
        inParty: Bool, karaokeOn: Bool, song: Song, deviceIsHot: Bool,
        current: AutomixSong, next: AutomixSong?, nextIsVideo: Bool = false, plan: MixPlan?, position: TimeInterval
    ) -> String {
        if inParty { return L10n.automixStoppedInParty }
        if karaokeOn { return L10n.automixStoppedKaraoke }
        if song.isVideoOrigin || song.isVideo { return L10n.automixNotSupportedVideo }
        // Neither song is measured for a pair with a video in it, so there is nothing to wait for.
        if nextIsVideo { return "Automix · no mix: the next song is a music video" }
        // "waiting" alone would read as stuck.
        if deviceIsHot, current.state == .waiting || next?.state == .waiting { return L10n.automixWaitingCool }
        if let plan { return describe(plan, position: position) }
        let nextLabel = next.map { label($0, side: $0.analysis.headBeats) } ?? "none"
        return "Automix · this song: \(label(current, side: current.analysis.tailBeats)) · next: \(nextLabel)"
    }

    // English on Android too: figures for whoever is chasing a mix, not prose.

    /// "Automix · bass swap in 24 s · 8 bars · next at 1.017× · groove: one tempo, …".
    private static func describe(_ plan: MixPlan, position: TimeInterval) -> String {
        let seconds = plan.mixOut - position
        let when = seconds > 0 ? "in \(number(seconds.rounded(.up), 0)) s" : "now"
        // No blend to mark on the scrubber, so this line is the one place that says the join will be
        // gapless, and why.
        if plan.style.id == .seam {
            let why = plan.decision.why.prefix { $0 != ":" }
            return "Automix · gapless join \(when)" + (why.isEmpty ? "" : " · \(why)")
        }
        let length = plan.bars.map { "\($0) bars" } ?? "\(number(plan.duration, 1)) s"
        var stretch = ""
        if plan.style.beatMatched {
            stretch = abs(plan.rate - 1) < 0.0005 ? " · same tempo" : " · next at \(number(plan.rate, 3))×"
        }
        return "Automix · \(plan.style.name) \(when) · \(length)\(stretch) · \(plan.decision.strategy): \(plan.decision.why)"
    }

    /// "analysed (124 BPM A minor, model grid 0.82)", with the beats of the end the mix uses.
    private static func label(_ song: AutomixSong, side: BeatSide?) -> String {
        switch song.state {
        case .analysing: return "analysing…"
        case .waiting: return "waiting"
        case .failed: return "failed"
        case .analysed, .refining: break
        }
        let analysis = song.analysis
        guard analysis.isUsable else { return "failed" }
        let key = analysis.key.isEmpty ? "" : " \(analysis.key)"
        let grid = side == nil ? "dsp grid" : "model grid"
        let refining = song.state == .refining ? ", refining" : ""
        return "analysed (\(number((side?.bpm ?? analysis.bpm).rounded(), 0)) BPM\(key), "
            + "\(grid) \(number(side?.confidence ?? analysis.beatConfidence, 2))\(refining))"
    }

    private static func number(_ value: Double, _ decimals: Int) -> String {
        String(format: "%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

// MARK: - Quality badge

extension PlaybackQualityBadge {
    /// The badge in the app's language. "Dolby Atmos" is a trademark and stays as it is, as on
    /// Android.
    var playerLabel: String {
        switch self {
        case .upgrading(let alreadyHighQuality): return alreadyHighQuality ? L10n.highQualityUpgrading : L10n.upgradingQuality
        case .lossless: return L10n.lossless
        case .hiResLossless: return L10n.hiResLossless
        case .dolbyAtmos: return "Dolby Atmos"
        case .highQuality: return L10n.highQuality
        case .dataSaver: return L10n.dataSaver
        case .mediumQuality: return L10n.mediumQuality
        }
    }

    /// The glyph ahead of the label, as on Android: Dolby's double-D for Atmos, Apple Music's
    /// lossless wave for lossless and the search for it, at their own sizes in points; nil draws
    /// headphones.
    var playerAsset: (name: String, size: CGSize)? {
        switch self {
        case .dolbyAtmos: return ("DolbyAtmos", CGSize(width: 13, height: 9))
        case .lossless, .hiResLossless, .upgrading: return ("LosslessWave", CGSize(width: 15, height: 8))
        case .highQuality, .dataSaver, .mediumQuality: return nil
        }
    }

    var isUpgrading: Bool {
        if case .upgrading = self { return true }
        return false
    }

    /// Only confirmed lossless and spatial formats get space beside the artist.
    var miniPlayerLabel: String? {
        switch self {
        case .hiResLossless: return DownloadedQualityTier.hiResLossless.shortLabel
        case .lossless, .dolbyAtmos: return playerLabel
        case .upgrading, .highQuality, .mediumQuality, .dataSaver: return nil
        }
    }
}

// MARK: - Output names

@MainActor
enum PlayerOutputLabel {
    /// What to call an output on screen. Devices that carry their own name keep it; the built-in
    /// speaker and wired headphones get a label from here ("Kushagra's Phone", "This iPad",
    /// "Wired headphones").
    static func label(for device: AudioRouting.Device, accountName: String?, idiom: UIUserInterfaceIdiom) -> String {
        switch device.kind {
        case .phone: return builtIn(accountName: accountName, idiom: idiom)
        case .wired: return L10n.wiredHeadphones
        default: break
        }
        let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        switch device.kind {
        case .usb: return L10n.usbAudio
        case .hdmi: return L10n.hdmiOutput
        case .airPlay: return "AirPlay"
        case .car: return "CarPlay"
        case .phone: return builtIn(accountName: accountName, idiom: idiom)
        // Only the built-in output is the iPad's; a nameless external route keeps the old fallback.
        case .wired, .bluetooth, .other: return builtIn(accountName: accountName, idiom: .phone)
        }
    }

    /// The name of whatever is playing the music, for the caption under the transport — derived
    /// from the same list the output sheet shows, so the two never disagree.
    static func activeName(of devices: [AudioRouting.Device], accountName: String?, idiom: UIUserInterfaceIdiom) -> String {
        guard let active = devices.first(where: \.isActive) ?? devices.first else {
            return builtIn(accountName: accountName, idiom: idiom)
        }
        return label(for: active, accountName: accountName, idiom: idiom)
    }

    /// "Kushagra's iPad" when the account has a name, "This iPad" otherwise; the phone's wording
    /// everywhere else. The idiom is a parameter rather than read here so both cases are testable.
    static func builtIn(accountName: String?, idiom: UIUserInterfaceIdiom) -> String {
        let first = accountName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .first
        if isPad(idiom) {
            if let first, !first.isEmpty { return L10n.personalIpad(String(first)) }
            return L10n.thisIpad
        }
        if let first, !first.isEmpty { return L10n.personalPhone(String(first)) }
        return L10n.thisPhone
    }

    /// The built-in output belongs to an iPad, so it is named and drawn as one. The sheet's glyph
    /// and the caption both come through here, so they never disagree.
    static func isPad(_ idiom: UIUserInterfaceIdiom) -> Bool { idiom == .pad }

    static func symbol(for kind: AudioRouting.Kind, idiom: UIUserInterfaceIdiom) -> String {
        switch kind {
        case .phone: return isPad(idiom) ? "ipad" : "iphone"
        case .wired: return "headphones"
        case .usb: return "cable.connector"
        case .bluetooth: return "hifispeaker"
        case .hdmi: return "tv"
        case .airPlay: return "airplayaudio"
        case .car: return "car"
        case .other: return "speaker.wave.2"
        }
    }
}

// MARK: - Pipeline wording

extension AudioPipeline.StageKind {
    var playerTitle: String {
        switch self {
        case .trackInfo: return L10n.pipelineTrackInfo
        case .decoder: return L10n.pipelineDecoder
        case .resampler: return L10n.pipelineResampler
        case .dsp: return L10n.pipelineDsp
        case .outputDevice: return L10n.pipelineOutputDevice
        }
    }

    var playerSymbol: String {
        switch self {
        case .trackInfo: return "doc"
        case .decoder: return "cpu"
        case .resampler: return "slider.horizontal.3"
        case .dsp: return "waveform"
        case .outputDevice: return "speaker.wave.2"
        }
    }
}

enum PlayerPipelineWording {
    /// PlaybackPolicy names its rows in English; these are the ones the string catalog has.
    /// Labels it doesn't have ("Route", "Latency"…) were plain English on Android too.
    static func label(_ label: String) -> String {
        switch label {
        case "Source": return L10n.pipelineSource
        case "Format": return L10n.pipelineFormat
        case "Bit Depth": return L10n.pipelineBitDepth
        case "Sample Rate": return L10n.pipelineSampleRate
        case "Bitrate": return L10n.pipelineBitrate
        case "Channels": return L10n.pipelineChannels
        case "Decoder Name": return L10n.pipelineDecoderName
        case "I/O Rate": return L10n.pipelineIoRate
        case "Type": return L10n.pipelineType
        case "Cutoff": return L10n.pipelineCutoff
        case "Quality": return L10n.pipelineQuality
        case "PCM Format": return L10n.pipelinePcmFormat
        case "Gain": return L10n.pipelineLoudnessGain
        case "Measured": return L10n.pipelineLoudnessMeasured
        case "EQ Preset": return L10n.pipelineEqPreset
        case "Stereo Expand": return L10n.pipelineStereoExpand
        case "Buffers": return L10n.pipelineBuffers
        case "Output API": return L10n.pipelineOutputApi
        case "Bit-exact": return L10n.pipelineBitExact
        case "Device Name": return L10n.pipelineDeviceName
        case "Spatial Audio": return L10n.spatialAudio
        default: return label
        }
    }

    /// The DSP settings the pipeline reads, from the app's settings. The signal path the engine
    /// chose is the other half: a bit-transparent or Atmos item has no tap at all, so nothing the
    /// equalizer is set to reaches it.
    @MainActor
    static func dspSettings(_ settings: AppSettings, signalPath: PlaybackSignalPath?) -> AudioPipeline.DSPSettings {
        let tapped = !settings.pureAudio && (signalPath.map { $0 == .processed } ?? true)
        return AudioPipeline.DSPSettings(
            equalizerEnabled: settings.equalizerEnabled && tapped,
            equalizerDescription: settings.equalizerEnabled ? L10n.equalizer : nil,
            spatialAudio: settings.spatialAudio && tapped,
            loudnessNormalization: settings.effectiveLoudnessNormalization && tapped,
            playbackSpeed: settings.effectivePlaybackSpeed,
            tapped: tapped
        )
    }
}
