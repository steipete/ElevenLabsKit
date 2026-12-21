@testable import ElevenLabsKit
import Foundation
import Testing

struct StreamingAudioPlayerTests {
    @MainActor @Test(.timeLimit(.minutes(1))) func `stop cancels stream consumption`() async {
        let terminated = AsyncStream<Bool>.makeStream()
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            continuation.onTermination = { reason in
                if case .cancelled = reason { terminated.continuation.yield(true) }
                terminated.continuation.finish()
            }
        }

        let player = StreamingAudioPlayer()
        // The main actor cannot run stop until play suspends with its continuation installed.
        Task { @MainActor in _ = player.stop() }
        let result = await player.play(stream: stream)
        var events = terminated.stream.makeAsyncIterator()
        #expect(!result.finished)
        #expect(await events.next() == true)
    }
}
