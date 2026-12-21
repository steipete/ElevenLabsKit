import AudioToolbox
@testable import ElevenLabsKit
import Foundation
import OSLog
import Testing

final class QueueBuffers: @unchecked Sendable {
    private var buffers: [AudioQueueBufferRef] = []

    func allocate(_ size: UInt32) -> AudioQueueBufferRef {
        let buffer = UnsafeMutablePointer<AudioQueueBuffer>.allocate(capacity: 1)
        buffer.initialize(to: AudioQueueBuffer(
            mAudioDataBytesCapacity: size,
            mAudioData: .allocate(byteCount: Int(size), alignment: 1),
            mAudioDataByteSize: 0,
            mUserData: nil,
            mPacketDescriptionCapacity: 0,
            mPacketDescriptions: nil,
            mPacketDescriptionCount: 0
        ))
        buffers.append(buffer)
        return buffer
    }

    deinit {
        for buffer in buffers {
            buffer.pointee.mAudioData.deallocate()
            buffer.deinitialize(count: 1)
            buffer.deallocate()
        }
    }
}

private final class QueueProbe: @unchecked Sendable {
    private let buffers = QueueBuffers()
    private let lock = NSLock()
    private var packets: [UInt8] = []
    private var first: AudioQueueBufferRef?
    let started = DispatchSemaphore(value: 0)
    let stopped = DispatchSemaphore(value: 0)
    let disposed = DispatchSemaphore(value: 0)
    let closed = DispatchSemaphore(value: 0)
    let exhausted = DispatchSemaphore(value: 0)

    var enqueued: [UInt8] { lock.withLock { packets } }
    var firstBuffer: AudioQueueBufferRef? { lock.withLock { first } }

    func audio() -> AudioToolboxClient {
        var audio = AudioToolboxClient.live
        audio.fileStreamOpen = { _, _, _, _, stream in stream.pointee = OpaquePointer(bitPattern: 1); return noErr }
        audio.fileStreamClose = { _ in self.closed.signal(); return noErr }
        audio.fileStreamGetPropertyInfo = { _, _, _, _ in -1 }
        audio.queueNewOutput = { _, _, _, _, _, _, queue in queue.pointee = OpaquePointer(bitPattern: 2); return noErr }
        audio.queueAddPropertyListener = { _, _, _, _ in noErr }
        audio.queueAllocateBuffer = { _, size, buffer in buffer.pointee = self.buffers.allocate(size); return noErr }
        audio.queueEnqueueBuffer = { _, buffer, _, _ in
            self.lock.withLock {
                if self.first == nil { self.first = buffer }
                self.packets.append(buffer.pointee.mAudioData.load(as: UInt8.self))
                if self.packets.count == 3 { self.exhausted.signal() }
            }
            return noErr
        }
        audio.queueStart = { _, _ in self.started.signal(); return noErr }
        audio.queueStop = { _, _ in self.stopped.signal(); return noErr }
        audio.queueDispose = { _, _ in self.disposed.signal(); return noErr }
        audio.queueGetCurrentTime = { _, _, timestamp, _ in timestamp.pointee.mSampleTime = .nan; return noErr }
        return audio
    }
}

private func playback(_ audio: AudioToolboxClient) -> StreamingAudioPlayback {
    let playback = StreamingAudioPlayback(logger: Logger(), audio: audio, scheduleParseWork: { $0() })
    playback.start()
    var format = AudioStreamBasicDescription()
    format.mSampleRate = 44100
    playback.setupQueueIfNeeded(format)
    return playback
}

private func sendPacket(_ value: UInt8, to playback: StreamingAudioPlayback) {
    Data(repeating: value, count: 32768).withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { return }
        playback.handlePackets(numberBytes: UInt32(bytes.count), numberPackets: 1, inputData: base, packetDescriptions: nil)
    }
}

struct StreamingAudioPlaybackTests {
    @Test func `open failure closes the stream`() {
        let probe = QueueProbe()
        var audio = probe.audio()
        audio.fileStreamOpen = { _, _, _, _, stream in stream.pointee = OpaquePointer(bitPattern: 1); return -1 }
        StreamingAudioPlayback(logger: Logger(), audio: audio, scheduleParseWork: { $0() }).start()
        #expect(probe.closed.wait(timeout: .now()) == .success)
    }

    @Test func `parse error stops and disposes the queue`() {
        let probe = QueueProbe()
        var audio = probe.audio()
        audio.fileStreamParseBytes = { _, _, _, _ in -50 }
        let player = playback(audio)
        player.append(Data([0]))
        #expect(probe.stopped.wait(timeout: .now()) == .success)
        #expect(probe.disposed.wait(timeout: .now()) == .success)
        #expect(probe.closed.wait(timeout: .now()) == .success)
    }

    @Test func `finish flushes the last buffer and starts the queue`() {
        let probe = QueueProbe()
        let player = playback(probe.audio())
        sendPacket(1, to: player)
        player.finishInput()
        #expect(probe.enqueued == [1])
        #expect(probe.started.wait(timeout: .now()) == .success)
        #expect(probe.stopped.wait(timeout: .now()) == .success)
    }

    @Test func `stop ignores nonnumeric sample time`() {
        let probe = QueueProbe()
        let player = playback(probe.audio())
        #expect(player.stop(immediate: true) == nil)
        #expect(probe.stopped.wait(timeout: .now()) == .success)
    }

    enum Failure: CaseIterable { case allocation, enqueue, start, listener, drain }

    @Test(arguments: Failure.allCases)
    func `queue failure finishes without a return callback`(_ failure: Failure) {
        let probe = QueueProbe()
        var audio = probe.audio()
        switch failure {
        case .allocation: audio.queueAllocateBuffer = { _, _, _ in -50 }
        case .enqueue: audio.queueEnqueueBuffer = { _, _, _, _ in -50 }
        case .start: audio.queueStart = { _, _ in -50 }
        case .listener: audio.queueAddPropertyListener = { _, _, _, _ in -50 }
        case .drain: audio.queueStop = { _, _ in -50 }
        }
        let player = playback(audio)
        sendPacket(1, to: player)
        player.finishInput()
        #expect(probe.disposed.wait(timeout: .now()) == .success)
        #expect(probe.closed.wait(timeout: .now()) == .success)
        #expect(probe.disposed.wait(timeout: .now()) == .timedOut)
    }

    @Test(arguments: [true, false])
    func `fourth packet waits for a returned buffer or finish`(returnBuffer: Bool) throws {
        let probe = QueueProbe()
        let player = playback(probe.audio())
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            for value: UInt8 in 1...4 { sendPacket(value, to: player) }
            done.signal()
        }
        defer { player.finish(.init(finished: false, interruptedAt: nil)) }
        try #require(probe.exhausted.wait(timeout: .now() + 2) == .success)
        #expect(done.wait(timeout: .now() + 0.05) == .timedOut)
        if returnBuffer {
            let queue = try #require(OpaquePointer(bitPattern: 2))
            let buffer = try #require(probe.firstBuffer)
            outputCallbackProc(inUserData: Unmanaged.passUnretained(player).toOpaque(), inAQ: queue, inBuffer: buffer)
        } else {
            player.finish(.init(finished: false, interruptedAt: nil))
        }
        try #require(done.wait(timeout: .now() + 2) == .success)
        player.finishInput()
        #expect(probe.enqueued == (returnBuffer ? [1, 2, 3, 4] : [1, 2, 3]))
    }
}
