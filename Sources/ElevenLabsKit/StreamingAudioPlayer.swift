import Foundation
import OSLog

/// Playback result for a streaming audio session.
public struct StreamingPlaybackResult: Sendable {
    /// True when playback completed without interruption.
    public let finished: Bool
    /// Timestamp in seconds where playback stopped, if interrupted.
    public let interruptedAt: Double?

    public init(finished: Bool, interruptedAt: Double?) {
        self.finished = finished
        self.interruptedAt = interruptedAt
    }
}

/// Plays streamed MP3 packets through Audio Queue Services.
@MainActor
public final class StreamingAudioPlayer: NSObject {
    public static let shared = StreamingAudioPlayer()

    private let logger = Logger(subsystem: "com.steipete.clawdis", category: "talk.tts.stream")
    private var playback: StreamingAudioPlayback?
    private var streamTask: Task<Void, Never>?

    /// Starts playing a streaming audio payload.
    public func play(stream: AsyncThrowingStream<Data, Error>) async -> StreamingPlaybackResult {
        _ = stop()

        let playback = StreamingAudioPlayback(logger: logger)
        self.playback = playback

        let result = await withCheckedContinuation { continuation in
            playback.setContinuation(continuation)
            playback.start()

            self.streamTask = Task.detached {
                do {
                    for try await chunk in stream {
                        playback.append(chunk)
                    }
                    playback.finishInput()
                } catch {
                    playback.fail(error)
                }
            }
        }
        if self.playback === playback {
            self.playback = nil
            streamTask?.cancel()
            streamTask = nil
        }
        return result
    }

    /// Stops playback immediately and returns the interrupted timestamp.
    public func stop() -> Double? {
        guard let playback else { return nil }
        streamTask?.cancel()
        streamTask = nil
        let interruptedAt = playback.stop(immediate: true)
        playback.finish(StreamingPlaybackResult(finished: false, interruptedAt: interruptedAt))
        self.playback = nil
        return interruptedAt
    }
}
