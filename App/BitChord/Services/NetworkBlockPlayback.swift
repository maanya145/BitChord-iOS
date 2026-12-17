import BitChordCore
import Foundation
import Observation

/// Keeps the current source open pending without spending the engine's failure/skip budget.
@MainActor @Observable
final class NetworkBlockPlayback {
    private(set) var waiting: [String: Date] = [:]
    /// ``YouTubeNetworkBlock/refusing``, as of the last open that finished.
    private(set) var refusing = false
    let block: YouTubeNetworkBlock

    init(block: YouTubeNetworkBlock = .shared) { self.block = block }

    func wrapping(_ resolver: any StreamResolving, fallback: (any StreamResolving)? = nil) -> any StreamResolving {
        WaitingResolver(base: resolver, fallback: fallback, status: self, block: block)
    }

    private struct WaitingResolver: StreamResolving {
        let base: any StreamResolving
        let fallback: (any StreamResolving)?
        let status: NetworkBlockPlayback
        let block: YouTubeNetworkBlock

        func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
            let token = UUID()
            do {
                while true {
                    try Task.checkCancellation()
                    do {
                        let stream = try await base.resolveStream(for: song, request: request)
                        await status.finished(song.videoId, token: token)
                        return stream
                    } catch YouTubeNetworkError.blocked(let retryAt) {
                        if let fallback {
                            do {
                                let stream = try await fallback.resolveStream(for: song, request: request)
                                await status.finished(song.videoId, token: token)
                                return stream
                            } catch is CancellationError { throw CancellationError() }
                            catch { /* The original network block still owns this pending open. */ }
                        }
                        await status.wait(song.videoId, token: token, until: retryAt)
                        try await block.waitForCooldown { updated in
                            await status.wait(song.videoId, token: token, until: updated)
                        }
                    }
                }
            } catch {
                await status.finished(song.videoId, token: token)
                throw error
            }
        }
    }

    // Multiple opens can join a song; one cancelled waiter must not hide another's status.
    private var owners: [String: [UUID: Date]] = [:]

    private func wait(_ videoId: String, token: UUID, until date: Date) {
        guard owners[videoId]?[token] != date else { return }
        owners[videoId, default: [:]][token] = date
        waiting[videoId] = owners[videoId]?.values.max()
    }

    private func finished(_ videoId: String, token: UUID) async {
        owners[videoId]?[token] = nil
        waiting[videoId] = owners[videoId]?.values.max()
        if owners[videoId]?.isEmpty == true { owners[videoId] = nil }
        refusing = await block.refusing
    }

    /// The refusal hint for `videoId`'s status line. A block page's countdown keeps the slot.
    func showsRefusalHint(for videoId: String) -> Bool { refusing && waiting[videoId] == nil }
}
