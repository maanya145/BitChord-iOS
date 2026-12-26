import AVFoundation
import MediaToolbox
import AudioDSP
import os

/// One deck's processor, shared by every tap on that deck, with the bookkeeping that serialises
/// preparation onto the render thread.
///
/// AVFoundation prepares a queued item's tap while the current item is still rendering (that is how
/// the gapless advance is seamless), so a processor prepared from the tap's own prepare callback
/// would be re-initialised under the item still playing. Instead each tap prepares the processor
/// from its first process call, when it is the one rendering.
final class DeckProcessorBinding: Sendable {
    let processor: PlaybackAudioProcessor?

    private struct Owner: Equatable, Sendable {
        let context: ObjectIdentifier
        let format: AudioTapFormat
    }
    private let owner = OSAllocatedUnfairLock<Owner?>(initialState: nil)

    init(processor: PlaybackAudioProcessor?) {
        self.processor = processor
    }

    /// Returns true when `context` has just taken the processor over (so it must prepare and begin).
    func claim(by context: TapContext, format: AudioTapFormat) -> Bool {
        let next = Owner(context: ObjectIdentifier(context), format: format)
        return owner.withLock { current in
            guard current != next else { return false }
            current = next
            return true
        }
    }

    func release(by context: TapContext) -> Bool {
        let id = ObjectIdentifier(context)
        return owner.withLock { current in
            guard current?.context == id else { return false }
            current = nil
            return true
        }
    }
}

/// Everything one item's tap needs, retained by the tap for its lifetime.
final class TapContext: Sendable {
    let item: PlayableItem
    let loudnessDb: Double?
    let binding: DeckProcessorBinding
    let silence: LiveSilenceDetector
    /// Written only by the render thread, read once by the main side: peaks packed as (input,
    /// output), frames seen, and 1 once an output sample was not finite. No locks or allocation.
    let peaks = AtomicWord()
    let soundFrames = AtomicWord()
    let nonFinite = AtomicWord()
    /// 1 from `resetSoundRecord` until the render thread's next buffer clears the record, so the
    /// words above have one writer.
    let soundRecordStale = AtomicWord()

    private struct State: Sendable {
        var format: AudioTapFormat?
        var maximumFrames = 0
        var framesProcessed = 0
        var nextStart: Double?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(item: PlayableItem, loudnessDb: Double?, binding: DeckProcessorBinding, silence: LiveSilenceDetector) {
        self.item = item
        self.loudnessDb = loudnessDb
        self.binding = binding
        self.silence = silence
    }

    /// Frames that have passed through this tap, for tests and diagnostics.
    var processedFrameCount: Int { state.withLock { $0.framesProcessed } }

    var currentFormat: AudioTapFormat? { state.withLock { $0.format } }

    fileprivate func prepare(maxFrames: Int, asbd: AudioStreamBasicDescription) {
        let format = AudioTapFormat(asbd)
        state.withLock { state in
            state.format = format
            state.maximumFrames = maxFrames
            state.nextStart = nil
        }
    }

    fileprivate func unprepare() {
        if binding.release(by: self) { binding.processor?.reset() }
    }

    fileprivate func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, range: CMTimeRange, endOfStream: Bool) {
        guard frames > 0 else { return }
        // A preroll may report a time far before the item. After a seek the
        // range may be invalid. In either case continue from the previous buffer.
        let time = range.start.seconds
        let reported = range.start.isNumeric && time.isFinite && time > -1
        let duration = range.duration.seconds
        let hasDuration = reported && range.duration.isNumeric && duration.isFinite && duration > 0
        let (format, maxFrames, start, span) = state.withLock { state in
            let start = reported ? time : (state.nextStart ?? 0)
            // At other playback speeds only the source duration reflects the item's clock.
            let span = hasDuration ? duration : Double(frames) / (state.format?.sampleRate ?? 44_100)
            state.nextStart = start + span
            state.framesProcessed += frames
            return (state.format, state.maximumFrames, start, span)
        }

        guard let format else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        if format.isFloat, let processor = binding.processor {
            if binding.claim(by: self, format: format) {
                processor.prepare(format: format, maximumFrames: max(maxFrames, frames))
                processor.beginItem(item, loudnessDb: loudnessDb)
            }
            let timing = AudioTapTiming(
                sourceFramePosition: reported ? Int64(exactly: (start * format.sampleRate).rounded()) : nil,
                sourceFrameCount: reported ? Int64(exactly: (span * format.sampleRate).rounded()) : nil,
                isEndOfStream: endOfStream
            )
            if soundRecordStale.load() != 0 {
                peaks.store(0); soundFrames.store(0); nonFinite.store(0); soundRecordStale.store(0)
            }
            let inPeak = Self.peak(buffers)
            processor.process(buffers, frameCount: frames, format: format, timing: timing)
            let outPeak = Self.peak(buffers)
            let (oldIn, oldOut) = FloatPair.unpack(peaks.load())
            peaks.store(FloatPair.pack(max(oldIn, inPeak), outPeak.isFinite ? max(oldOut, outPeak) : oldOut))
            if !outPeak.isFinite { nonFinite.store(1) }
            soundFrames.store(soundFrames.load() + Int64(frames))
        }
        silence.feed(buffers, frameCount: frames, format: format, sourceStart: start, sourceEnd: start + span)
    }
}

extension TapContext {
    /// Largest magnitude in float buffers; NaN or infinity if any sample is not finite.
    static func peak(_ buffers: UnsafeMutableAudioBufferListPointer) -> Float {
        var peak: Float = 0
        for buffer in buffers {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            for i in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.size {
                let v = abs(data[i])
                if !v.isFinite { return v }
                peak = max(peak, v)
            }
        }
        return peak
    }

    /// Clears the record so a later `soundProblem` covers only what follows.
    func resetSoundRecord() {
        soundRecordStale.store(1)
    }

    /// What is wrong with the sound since `resetSoundRecord`, or nil when it is fine. A silent input
    /// (a quiet intro) with a silent output is fine; only output that lost an audible input is not.
    static func soundProblem(frames: Int64, inPeak: Float, outPeak: Float, nonFinite: Bool, positionMoved: Bool) -> String? {
        let audible: Float = 1e-4 // about -80 dBFS
        if frames == 0 { return positionMoved ? "no frames reached the tap while the position moved" : nil }
        if nonFinite { return "the processed output held a non-finite sample" }
        if inPeak > audible, outPeak <= audible { return "the output was silent while the input was not" }
        return nil
    }

    func soundProblem(positionMoved: Bool) -> String? {
        guard binding.processor != nil, currentFormat?.isFloat != false else { return nil }
        let frames = soundRecordStale.load() != 0 ? 0 : soundFrames.load()
        let (inPeak, outPeak) = FloatPair.unpack(peaks.load())
        guard let problem = Self.soundProblem(frames: frames, inPeak: inPeak, outPeak: outPeak,
                                              nonFinite: nonFinite.load() != 0, positionMoved: positionMoved) else { return nil }
        return problem + String(format: " (%lld frames, input peak %.5f, output peak %.5f)", frames, inPeak, outPeak)
    }
}

enum AudioTap {
    /// A tap calling into `context`, or nil if the system refused one — playback then simply runs
    /// unprocessed.
    ///
    /// Post-effects, like AudioDSP's own tap. The engine puts no volume ramps on the audio mix (a
    /// crossfade moves `AVPlayer.volume`, which applies after any tap, so the processor and the
    /// silence detector always see the track at full level), so the placement changes nothing
    /// audible — but measured on a Mac, a pre-effects tap delays the moment a started player is
    /// heard by about 0.45 s against 0.25 s for a post-effects one, and that delay is exactly what a
    /// crossfade has to start early to hide.
    static func make(context: TapContext) -> MTAudioProcessingTap? {
        let retained = Unmanaged.passRetained(context)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retained.toOpaque(),
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: tapUnprepare,
            process: tapProcess
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            retained.release()
            return nil
        }
        return tap
    }

    /// An audio mix carrying a tap on `track`.
    static func audioMix(for track: AVAssetTrack, context: TapContext) -> AVAudioMix? {
        guard let tap = make(context: context) else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }
}

private func context(of tap: MTAudioProcessingTap) -> TapContext {
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, maxFrames, format in
    context(of: tap).prepare(maxFrames: Int(maxFrames), asbd: format.pointee)
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    context(of: tap).unprepare()
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, numberFrames, _, bufferList, framesOut, flagsOut in
    var range = CMTimeRange.invalid
    let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferList, flagsOut, &range, framesOut)
    guard status == noErr else {
        framesOut.pointee = 0
        return
    }
    let endOfStream = flagsOut.pointee & kMTAudioProcessingTapFlag_EndOfStream != 0
    context(of: tap).process(bufferList, frames: Int(framesOut.pointee), range: range, endOfStream: endOfStream)
}
