import AudioToolbox
@testable import ElevenLabsKit
import Foundation
import OSLog
import Testing

private final class TeardownProbe: @unchecked Sendable {
    struct Snapshot {
        let closes: Int
        let unsafeClose: Bool
        let unsafeStop: Bool
        let unsafeDispose: Bool
    }

    private let lock = NSLock()
    private let buffers = QueueBuffers()
    let parsingStarted = DispatchSemaphore(value: 0)
    let releaseParse = DispatchSemaphore(value: 0)
    let closed = DispatchSemaphore(value: 0)
    private var closes = 0
    private var parsing = false
    private var inCallback = false
    private var unsafeClose = false
    private var unsafeStop = false
    private var unsafeDispose = false
    private var clientAddress: UInt = 0

    func opened(_ client: UnsafeMutableRawPointer?) {
        lock.withLock { clientAddress = UInt(bitPattern: client) }
    }

    func client() -> UnsafeMutableRawPointer? {
        lock.withLock { UnsafeMutableRawPointer(bitPattern: clientAddress) }
    }

    func setParsing(_ value: Bool) {
        lock.withLock { parsing = value }
    }

    func setInCallback(_ value: Bool) {
        lock.withLock { inCallback = value }
    }

    func close() -> Int {
        lock.withLock {
            closes += 1
            unsafeClose = unsafeClose || parsing
            return closes
        }
    }

    func stop() {
        lock.withLock { unsafeStop = unsafeStop || parsing }
    }

    func dispose() {
        lock.withLock { unsafeDispose = unsafeDispose || inCallback }
    }

    func snapshot() -> Snapshot {
        lock.withLock {
            Snapshot(closes: closes, unsafeClose: unsafeClose, unsafeStop: unsafeStop, unsafeDispose: unsafeDispose)
        }
    }

    func blockedParser() -> AudioToolboxClient {
        var client = audio()
        client.fileStreamParseBytes = { _, _, _, _ in
            self.setParsing(true)
            self.parsingStarted.signal()
            _ = self.releaseParse.wait(timeout: .now() + 2)
            self.setParsing(false)
            return noErr
        }
        return client
    }

    func audio() -> AudioToolboxClient {
        var audio = AudioToolboxClient.live
        audio.fileStreamOpen = { client, _, _, _, stream in
            self.opened(client)
            stream.pointee = OpaquePointer(bitPattern: 1)
            return noErr
        }
        audio.fileStreamParseBytes = { _, _, _, _ in noErr }
        audio.fileStreamGetPropertyInfo = { _, _, _, _ in -1 }
        audio.fileStreamClose = { _ in
            _ = self.close()
            self.closed.signal()
            return noErr
        }
        audio.queueNewOutput = { _, _, _, _, _, _, queue in
            queue.pointee = OpaquePointer(bitPattern: 2)
            return noErr
        }
        audio.queueAddPropertyListener = { _, _, _, _ in noErr }
        audio.queueAllocateBuffer = { _, size, buffer in buffer.pointee = self.buffers.allocate(size); return noErr }
        audio.queueEnqueueBuffer = { _, _, _, _ in noErr }
        audio.queueStart = { _, _ in noErr }
        audio.queueStop = { _, _ in self.stop(); return noErr }
        audio.queueDispose = { _, _ in self.dispose(); return noErr }
        audio.queueGetCurrentTime = { _, _, timestamp, _ in timestamp.pointee.mSampleTime = 0; return noErr }
        audio.queueGetProperty = { _, _, data, _ in
            data.assumingMemoryBound(to: UInt32.self).pointee = 0
            return noErr
        }
        return audio
    }
}

@Suite(.serialized) struct StreamingAudioTeardownTests {
    private func startQueue(_ audio: AudioToolboxClient) -> StreamingAudioPlayback {
        let playback = StreamingAudioPlayback(logger: Logger(), audio: audio)
        playback.start()
        var format = AudioStreamBasicDescription()
        format.mSampleRate = 44100
        playback.setupQueueIfNeeded(format)
        return playback
    }

    @Test func `competing finishes close the stream once`() throws {
        let probe = TeardownProbe()
        let closing = DispatchSemaphore(value: 0)
        let releaseClose = DispatchSemaphore(value: 0)
        var audio = probe.audio()
        audio.fileStreamClose = { _ in
            if probe.close() == 1 {
                closing.signal()
                _ = releaseClose.wait(timeout: .now() + 2)
            }
            probe.closed.signal()
            return noErr
        }
        let playback = StreamingAudioPlayback(logger: Logger(), audio: audio)
        playback.start()
        playback.finishInput()
        defer { releaseClose.signal() }
        try #require(closing.wait(timeout: .now() + 1) == .success)

        playback.finish(StreamingPlaybackResult(finished: false, interruptedAt: nil))
        #expect(probe.snapshot().closes == 1)
        releaseClose.signal()
        try #require(probe.closed.wait(timeout: .now() + 1) == .success)
        playback.finish(StreamingPlaybackResult(finished: false, interruptedAt: nil))
        #expect(probe.snapshot().closes == 1)
    }

    @Test func `finish waits for parsing and retains playback until close`() throws {
        let probe = TeardownProbe()
        let audio = probe.blockedParser()
        var playback: StreamingAudioPlayback? = StreamingAudioPlayback(logger: Logger(), audio: audio)
        let isAlive = { [weak playback] in playback != nil }
        playback?.start()
        playback?.append(Data([0]))
        defer { probe.releaseParse.signal() }
        try #require(probe.parsingStarted.wait(timeout: .now() + 1) == .success)

        playback?.finish(StreamingPlaybackResult(finished: false, interruptedAt: nil))
        playback = nil
        #expect(isAlive())
        #expect(probe.snapshot().closes == 0)
        probe.releaseParse.signal()
        try #require(probe.closed.wait(timeout: .now() + 1) == .success)
        #expect(probe.snapshot().closes == 1)
        #expect(!probe.snapshot().unsafeClose)
    }

    @Test func `stop and input completion do not dispose an active parser`() throws {
        let probe = TeardownProbe()
        let stopped = DispatchSemaphore(value: 0)
        let audio = probe.blockedParser()
        let playback = startQueue(audio)
        playback.append(Data([0]))
        defer { probe.releaseParse.signal() }
        try #require(probe.parsingStarted.wait(timeout: .now() + 1) == .success)

        Thread.detachNewThread {
            _ = playback.stop(immediate: true)
            playback.finish(StreamingPlaybackResult(finished: false, interruptedAt: nil))
            stopped.signal()
        }
        playback.finishInput()
        playback.finish(StreamingPlaybackResult(finished: false, interruptedAt: nil))
        #expect(probe.snapshot().closes == 0)
        probe.releaseParse.signal()
        try #require(stopped.wait(timeout: .now() + 1) == .success)
        try #require(probe.closed.wait(timeout: .now() + 1) == .success)
        #expect(probe.snapshot().closes == 1)
        #expect(!probe.snapshot().unsafeClose)
        #expect(!probe.snapshot().unsafeStop)
    }

    @Test func `immediate stop wakes a parser waiting for an audio buffer`() throws {
        let probe = TeardownProbe()
        let waiting = DispatchSemaphore(value: 0)
        let returned = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        var audio = probe.audio()
        audio.fileStreamParseBytes = { _, count, data, _ in
            guard let client = probe.client(), let data else { return -1 }
            let playback = Unmanaged<StreamingAudioPlayback>.fromOpaque(client).takeUnretainedValue()
            probe.setParsing(true)
            for index in 0..<4 {
                if index == 3 {
                    waiting.signal()
                }
                playback.handlePackets(numberBytes: count, numberPackets: 1, inputData: data, packetDescriptions: nil)
            }
            probe.setParsing(false)
            returned.signal()
            return noErr
        }
        let playback = startQueue(audio)
        playback.append(Data(repeating: 1, count: 32768))
        defer { playback.finish(StreamingPlaybackResult(finished: false, interruptedAt: nil)) }
        try #require(waiting.wait(timeout: .now() + 1) == .success)
        #expect(returned.wait(timeout: .now() + 0.05) == .timedOut)

        Thread.detachNewThread {
            _ = playback.stop(immediate: true)
            playback.finish(StreamingPlaybackResult(finished: false, interruptedAt: nil))
            stopped.signal()
        }
        try #require(stopped.wait(timeout: .now() + 1) == .success)
        try #require(probe.closed.wait(timeout: .now() + 1) == .success)
        #expect(probe.snapshot().closes == 1)
        #expect(!probe.snapshot().unsafeClose)
        #expect(!probe.snapshot().unsafeStop)
    }

    @Test func `queue callback defers disposal until the callback returns`() throws {
        let probe = TeardownProbe()
        var audio = probe.audio()
        audio.queueStop = { queue, _ in
            probe.setInCallback(true)
            isRunningCallbackProc(inUserData: probe.client(), inAQ: queue, inID: kAudioQueueProperty_IsRunning)
            probe.setInCallback(false)
            return noErr
        }
        let playback = startQueue(audio)
        var byte: UInt8 = 1
        playback.handlePackets(numberBytes: 1, numberPackets: 1, inputData: &byte, packetDescriptions: nil)
        playback.finishInput()

        try #require(probe.closed.wait(timeout: .now() + 1) == .success)
        #expect(probe.snapshot().closes == 1)
        #expect(!probe.snapshot().unsafeDispose)
    }
}
