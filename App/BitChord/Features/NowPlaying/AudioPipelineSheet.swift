import BitChordCore
import Playback
import PlaybackPolicy
import SwiftUI

/// The audio pipeline, stage by stage: Track Info → Decoder → Resampler → DSP → Output Device
/// (ports ui/components/AudioPipelineDialog.kt).
///
/// Whether the decoded samples reach the output unaltered is stated outright in the DSP stage's
/// Bit-exact row, naming the first thing altering them — which is also the first thing to change
/// to get it back. While the track plays, a pulse travels down the signal bus between the stages.
/// Android's centred frosted card becomes a sheet on iOS, keeping its header, groups and the
/// full-width Done at the foot.
struct AudioPipelineSheet: View {
    let pipeline: AudioPipeline
    var isPlaying: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Text(L10n.audioPipeline)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.audioPipelineSubtitle)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 19)
            Divider().overlay(Color.white.opacity(0.12))
            ScrollView {
                PipelineStages(
                    stages: pipeline.stages,
                    flowing: isPlaying && scenePhase == .active && !reduceMotion && !settings.reduceAnimation
                )
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            Divider().overlay(Color.white.opacity(0.12))
            Button {
                dismiss()
            } label: {
                Text(L10n.done)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pipeline.done")
        }
        .accessibilityIdentifier(pipeline.isSignalAltered ? "nowPlaying.pipelineSheet.altered" : "nowPlaying.pipelineSheet")
    }

    /// The pipeline for what's playing: the measured stream, the output route, and the DSP settings
    /// behind the engine's signal path.
    @MainActor
    static func build(player: PlayerController, settings: AppSettings) -> AudioPipeline {
        AudioPipeline.build(
            stats: PlayerQuality.snapshot(player: player),
            output: AudioOutputStatus.shared.current,
            dsp: PlayerPipelineWording.dspSettings(settings, signalPath: player.signalPath)
        )
    }
}

/// All stages use one clock and the measured distance between the first and last icons.
private struct PipelineStages: View {
    let stages: [AudioPipeline.Stage]
    let flowing: Bool
    @State private var centers: [AudioPipeline.StageKind: CGFloat] = [:]
    @State private var started = Date()
    @Namespace private var lane

    var body: some View {
        let origin = started
        let first = centers[.trackInfo] ?? 0
        let last = centers[.outputDevice] ?? 0
        let running = flowing && last > first
        TimelineView(.animation(paused: !running)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(origin))
            let phase = elapsed.truncatingRemainder(dividingBy: 2.4) / 2.4
            let pulse = first + (last - first) * min(1, phase / 0.85)
            let visibility = running ? min(1, max(0, (0.95 - phase) / 0.10)) : 0
            VStack(alignment: .leading, spacing: 0) {
                ForEach(stages) { stage in
                    let distance = abs(pulse - (centers[stage.kind] ?? 0))
                    let glow = distance < 24 ? visibility * (0.5 + 0.5 * cos(.pi * distance / 24)) : 0
                    StageView(stage: stage, glow: glow)
                        .equatable()
                        .padding(.bottom, stage.kind == .outputDevice ? 0 : 18)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.frame(in: .named(lane)).minY + 12
                        } action: { y in
                            centers[stage.kind] = y
                        }
                }
            }
            .coordinateSpace(name: lane)
            .background(alignment: .topLeading) {
                if last > first {
                    SignalBus(pulse: pulse - first, visibility: visibility, flowing: running)
                        .frame(width: 24, height: last - first)
                        .offset(y: first)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .onChange(of: flowing) { _, active in
            if active { started = Date() }
        }
    }
}

private struct StageView: View, Equatable {
    let stage: AudioPipeline.Stage
    let glow: Double

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: stage.kind.playerSymbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.80 + 0.20 * glow))
                .frame(width: 24, height: 24)
                .background {
                    Circle().fill(Color(white: 0.075)).frame(width: 23, height: 23)
                    Circle().fill(RadialGradient(
                        colors: [.white.opacity(0.04 + 0.10 * glow), .white.opacity(0.10 + 0.24 * glow), .clear],
                        center: .center, startRadius: 0, endRadius: 16.5
                    ))
                    .frame(width: 33, height: 33)
                    Circle().stroke(.white.opacity(0.20 * glow), lineWidth: 2).frame(width: 25.4, height: 25.4)
                    Circle().stroke(.white.opacity(0.35 + 0.55 * glow), lineWidth: 1 + 0.5 * glow)
                        .frame(width: 23, height: 23)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(stage.kind.playerTitle)
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.65 + 0.32 * glow))
                    .frame(minHeight: 24)
                    .accessibilityAddTraits(.isHeader)
                StageReadings(rows: stage.rows)
            }
        }
    }
}

private struct StageReadings: View {
    let rows: [AudioPipeline.Row]

    var body: some View {
        ForEach(rows, id: \.self) { row in
            HStack(alignment: .firstTextBaseline) {
                Text(PlayerPipelineWording.label(row.label))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer(minLength: 12)
                // Matching rates cannot verify the samples after the iOS mixer.
                Text(row.label == "Bit-exact" && row.value.hasPrefix("Yes")
                     ? L10n.pipelineBitAccuracyUnverified : row.value)
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.trailing)
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The opaque node faces mask the bus as the pulse crosses each stage.
private struct SignalBus: View {
    let pulse: CGFloat
    let visibility: Double
    let flowing: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(flowing ? 0.28 : 0.18))
                .frame(width: 2)
                .shadow(color: .white.opacity(flowing ? 0.20 : 0), radius: 2)
            if visibility > 0 {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .white.opacity(0.45), location: 0.50),
                    .init(color: .white.opacity(0.98), location: 0.86),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .frame(width: 2.25, height: 46)
                .shadow(color: .white.opacity(0.55), radius: 3)
                .opacity(visibility)
                .offset(y: pulse - 38)
                Circle()
                    .fill(.white)
                    .frame(width: 3.5, height: 3.5)
                    .shadow(color: .white, radius: 4)
                    .opacity(visibility)
                    .offset(y: pulse - 1.75)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }
}
