import AudioCache
import AVFoundation
import BitChordCore

extension AudioPlayerEngine: CrossfadeHost {
    var activeTransitionDeck: TransitionDeck { active }
    var standbyTransitionDeck: TransitionDeck { standby }

    /// The current item, once its entry is on the session deck.
    var transitionCurrentItem: PlayableItem? {
        guard let entry = active.current, entry.item.id == currentItem?.id else { return nil }
        return entry.item
    }

    var transitionUpcomingItem: PlayableItem? { upcomingItem }

    var transitionCurrentEnd: TimeInterval? { active.current?.effectiveEnd }

    var transitionUpcomingDuration: TimeInterval? {
        if let queued = active.queued, queued.item.id == upcomingItem?.id, let length = queued.duration { return length }
        return upcomingItem?.duration
    }

    var crossfadeSeconds: TimeInterval { crossfadeDuration }
    var automixActive: Bool { automixEnabled }
    var sleepsAfterCurrentTrack: Bool { sleepTimer?.afterTrack == true }
    var playbackSpeed: Float { rate }
    var now: TimeInterval { clock.now }

    func armIncoming(_ item: PlayableItem, cue: TimeInterval, rate: Float) {
        let deck = standby
        armTask?.cancel()
        deck.retire(rate: rate)
        deck.volume = 0
        armTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (entry, at) = try await self.blendEntry(for: item, on: deck, cue: cue)
                guard self.crossfade.armedIncomingID == item.id, deck === self.standby else { return }
                deck.pause()
                deck.volume = 0
                deck.rate = rate
                deck.setCurrent(entry, at: at)
                deck.preroll()
            } catch is CancellationError {
                return
            } catch {
                PlaybackLog.warning("arming \(item.id) failed: \(error)", about: item.trackID, error: error)
                self.crossfade.onArmFailed(itemID: item.id)
            }
        }
    }

    /// The standby's copy of `item` with the audio the blend plays in reach, and where it starts:
    /// `cue`, or past a silent intro.
    ///
    /// A segmented copy opened early, for the queue, knows only the fragments that were in then, and
    /// never more of it, even with the whole file on disk. A cue past those lands on the last of them
    /// with nothing to play, and the song came in silent. A new asset over the same bytes knows what
    /// is there now. While even that falls short this keeps looking, until the controller gives the
    /// blend up (``CrossfadeController/armTimeout``) and the song follows plainly.
    private func blendEntry(for item: PlayableItem, on deck: PlaybackDeck, cue: TimeInterval) async throws -> (DeckEntry, at: TimeInterval) {
        let spec = crossfade.currentSpec
        var entry = try await makeEntry(for: item, on: deck, preciselyTimed: cue > 0.05)
        var at = cue
        if skipSilence, cue <= 0.05, let lead = await leadingSkipTarget(for: item.id) { at = lead }
        guard let length = entry.knownLength else { return (entry, at) }
        let whole = length - DeckEntry.arrivingMargin
        let needed = min(at + (spec?.overlap ?? 0) * (spec?.incomingRate ?? 1), whole)
        var read = try await entry.asset.load(.duration).seconds
        if read >= whole { return (entry, at) }
        if read >= needed, await !AudioStreamCache.isWhole(entry.asset) { return (entry, at) }
        PlaybackLog.info("\(item.id): opened when \(String(format: "%.1f of %.1f", read, length))s was in; opening it again for the blend", about: item.trackID)
        while true {
            try Task.checkCancellation()
            if let opened = openedAudio[item.id] {
                openedAudio[item.id] = OpenedAudio(
                    asset: AudioStreamCache.preciselyTimed(opened.asset), loudnessDb: opened.loudnessDb,
                    declaredFormat: opened.declaredFormat, settlesFormat: opened.settlesFormat
                )
            }
            entry = try await makeEntry(for: item, on: deck, preciselyTimed: cue > 0.05)
            read = try await entry.asset.load(.duration).seconds
            if read >= needed { return (entry, at) }
            try await Task.sleep(for: .seconds(1))
        }
    }

    func handOffToStandby() {
        let outgoing = active
        let incoming = standby
        active = incoming
        standby = outgoing
        // The outgoing deck runs up to its track's natural end and stops there, which the controller
        // reads as the tail being spent. It was told so long before (`blendsNext`); from here on its
        // queued copy is nobody's, and nothing may send it on into the track playing on the other deck.
        outgoing.stopAdvancingToQueued()
        updateAdvancePolicy()
        guard let entry = incoming.current else { return }
        PlaybackLog.debug("handoff at cue=\(incoming.position)s out=\(outgoing.position)s", about: entry.item.trackID)
        itemBecameCurrent(entry.item, reason: .crossfade)
        entryBecameCurrent(entry)
        incoming.checkSoundAfterBlend()
    }

    func retire(_ deck: TransitionDeck) {
        guard let deck = deck as? PlaybackDeck else { return }
        if deck === standby { armTask?.cancel() }
        deck.retire(rate: rate)
    }

    func finishSleepFade(on deck: TransitionDeck) {
        deck.playWhenReady = false
        deck.volume = 1
        if (deck as? PlaybackDeck) === active {
            setPlayWhenReady(false)
            updatePlayingState()
            publishNowPlaying()
            checkpoint()
        }
        cancelSleepTimer()
    }

    func transitionStateChanged(isTransitioning: Bool) {
        self.isTransitioning = isTransitioning
        // Off a beat match's tempo, and onto a speed the listener picked during the blend.
        if !isTransitioning {
            if standby.rate != rate { standby.rate = rate }
            settleRate()
        }
        syncBackgroundLoops()
    }

    func mixInProgressChanged(_ inProgress: Bool) {
        if isSmartMixInProgress != inProgress { isSmartMixInProgress = inProgress }
    }

    func transitionWindowChanged(_ window: TransitionWindow?) {
        if transitionWindow != window { transitionWindow = window }
    }
}
