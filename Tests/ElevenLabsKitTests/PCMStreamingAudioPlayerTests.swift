import AVFoundation
@testable import ElevenLabsKit
import Testing

@MainActor
private final class FakePCMPlayerNode: PCMPlayerNodeing {
    var isPlaying = false
    var currentTimeSecondsValue: Double?
    var startedBeforeScheduling = false
    var callbackTypes: [AVAudioPlayerNodeCompletionCallbackType] = []
    var callbacks: [@Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void] = []
    let scheduled = AsyncStream<Int>.makeStream()

    func attach(to _: AVAudioEngine) {}
    func connect(to _: AVAudioEngine, format _: AVAudioFormat) {}

    func scheduleBuffer(
        _ buffer: AVAudioPCMBuffer,
        completionCallbackType: AVAudioPlayerNodeCompletionCallbackType,
        completionHandler: @escaping @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void
    ) {
        callbackTypes.append(completionCallbackType)
        callbacks.append(completionHandler)
        scheduled.continuation.yield(Int(buffer.frameLength))
    }

    func play() {
        startedBeforeScheduling = callbacks.isEmpty
        isPlaying = true
    }

    func stop() {
        isPlaying = false
    }

    func currentTimeSeconds() -> Double? {
        currentTimeSecondsValue
    }

    func player(beforeSchedulingBuffer: @escaping () async -> Void = {}) -> PCMStreamingAudioPlayer {
        PCMStreamingAudioPlayer(
            playerFactory: { self },
            engineFactory: { AVAudioEngine() },
            startEngine: { _ in },
            stopEngine: { _ in },
            beforeSchedulingBuffer: beforeSchedulingBuffer
        )
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PCMStreamingAudioPlayerTests {
    private func play(_ player: PCMStreamingAudioPlayer, chunks: [Int] = [4]) -> Task<StreamingPlaybackResult, Never> {
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            for count in chunks { continuation.yield(Data(repeating: 0, count: count)) }
            continuation.finish()
        }
        return Task { await player.play(stream: stream, sampleRate: 44100) }
    }

    @Test func `only played back buffers finish playback`() async {
        let fake = FakePCMPlayerNode()
        let player = fake.player()
        var events = fake.scheduled.stream.makeAsyncIterator()
        let task = play(player, chunks: [0, 4, 6])
        #expect(await events.next() == 2)
        #expect(await events.next() == 3)
        #expect(fake.callbackTypes == [.dataPlayedBack, .dataPlayedBack])
        #expect(!fake.startedBeforeScheduling)
        #expect(fake.isPlaying)
        fake.callbacks[0](.dataPlayedBack)
        fake.callbacks[1](.dataConsumed)
        await Task.yield()
        _ = player.stop()
        #expect(await !task.value.finished)
    }

    @Test func `play completes after the last buffer`() async {
        let fake = FakePCMPlayerNode()
        var events = fake.scheduled.stream.makeAsyncIterator()
        let task = play(fake.player(), chunks: [4, 6])
        _ = await events.next()
        _ = await events.next()
        for callback in fake.callbacks { callback(.dataPlayedBack) }
        let result = await task.value
        #expect(result.finished)
        #expect(result.interruptedAt == nil)
    }

    @Test func `stop during PCM stream returns interrupted timestamp`() async {
        let fake = FakePCMPlayerNode()
        fake.currentTimeSecondsValue = 1.25
        let player = fake.player()
        var events = fake.scheduled.stream.makeAsyncIterator()
        let task = play(player)
        _ = await events.next()
        #expect(player.stop() == 1.25)
        let result = await task.value
        #expect(!result.finished)
        #expect(result.interruptedAt == 1.25)
    }

    @Test func `stale buffer completion cannot finish replacement playback`() async {
        let fake = FakePCMPlayerNode()
        let player = fake.player()
        var events = fake.scheduled.stream.makeAsyncIterator()
        let first = play(player)
        _ = await events.next()
        let second = play(player)
        _ = await events.next()
        #expect(await !first.value.finished)
        fake.callbacks[0](.dataPlayedBack)
        await Task.yield()
        _ = player.stop()
        #expect(await !second.value.finished)
    }

    @Test func `stale buffer is never scheduled into replacement playback`() async {
        let fake = FakePCMPlayerNode()
        let blocked = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let player = fake.player {
            blocked.continuation.yield()
            for await _ in resume.stream { break }
        }
        var events = blocked.stream.makeAsyncIterator()
        let first = play(player)
        _ = await events.next()
        let second = play(player, chunks: [])
        #expect(await !first.value.finished)
        #expect(await second.value.finished)
        resume.continuation.finish()
        #expect(fake.callbacks.isEmpty)
    }
}
