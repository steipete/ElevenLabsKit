@testable import ElevenLabsKit
import Foundation
import os
import Testing

private final class FakeSocket: SpeechSocket {
    typealias Message = URLSessionWebSocketTask.Message
    private let replies = AsyncStream<Message>.makeStream()
    let sent = OSAllocatedUnfairLock(initialState: [String]())
    let closed = OSAllocatedUnfairLock(initialState: false)

    func send(_ message: Message) async throws {
        guard case let .string(text) = message else { throw URLError(.badServerResponse) }
        sent.withLock { $0.append(text) }
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        if (object?["text"] as? String)?.isEmpty == true { reply(#"{"isFinal":true,"audio":null}"#) }
    }

    func reply(_ text: String) {
        replies.continuation.yield(.string(text))
    }

    func receive() async throws -> Message {
        guard let message = await replies.stream.first(where: { _ in true }) else { throw CancellationError() }
        return message
    }

    func cancel() {
        closed.withLock { $0 = true }
        replies.continuation.finish()
    }
}

@Suite(.timeLimit(.minutes(1)))
struct WebSocketTests {
    private let api = ElevenLabsTTSClient(apiKey: "fixture")
    private let request = ElevenLabsTTSRequest(
        text: "First",
        modelId: "eleven_flash_v2_5",
        outputFormat: "pcm_16000",
        speed: 0.8,
        stability: 0.5,
        seed: 0,
        normalize: "OFF",
        language: "EN"
    )

    @Test func handshake() throws {
        var options = ElevenLabsSocketOptions()
        options.inactivityTimeout = 30
        options.autoMode = true
        options.syncAlignment = true
        options.enableSSMLParsing = false
        var request = request
        request.enableLogging = false
        let handshake = try api.socketRequest("voice", request, options)
        let url = try #require(handshake.url)
        #expect(url.scheme == "wss")
        #expect(url.host == "api.elevenlabs.io")
        #expect(url.path == "/v1/text-to-speech/voice/stream-input")
        #expect(handshake.value(forHTTPHeaderField: "xi-api-key") == "fixture")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let expected = ["model_id": "eleven_flash_v2_5", "output_format": "pcm_16000", "language_code": "en",
                        "seed": "0", "apply_text_normalization": "off", "auto_mode": "true", "enable_ssml_parsing": "false",
                        "sync_alignment": "true", "inactivity_timeout": "30", "enable_logging": "false"]
        #expect(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }) == expected)
    }

    @Test func `rejects unsupported options`() {
        var options = ElevenLabsSocketOptions()
        options.chunkLengthSchedule = [49]
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.socketRequest("v", request, options) }
        options.chunkLengthSchedule = [50, 500]
        options.inactivityTimeout = 181
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.socketRequest("v", request, options) }
        options.inactivityTimeout = 180
        var sample = request
        sample.nextText = "Next"
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.socketRequest("v", sample, options) }
        sample.nextText = nil
        sample.pronunciationDictionaryLocators = [.init(pronunciationDictionaryId: "id")]
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.socketRequest("v", sample, options) }
        for model in ["eleven_v3", "eleven_v3_conversational", "eleven_v4", "eleven_v4_turbo"] {
            #expect(throws: ElevenLabsInvalidRequest.self) { try api.socketRequest("v", .init(text: "", modelId: model), options) }
        }
    }

    @Test func duplex() async throws {
        let socket = FakeSocket()
        var options = ElevenLabsSocketOptions()
        options.chunkLengthSchedule = [50, 100]
        var sample = request
        sample.pronunciationDictionaryLocators = [.init(pronunciationDictionaryId: "d", versionId: "v")]
        let input = AsyncThrowingStream<ElevenLabsTextChunk, Error>.makeStream()
        let output = AsyncThrowingStream<ElevenLabsTimedAudio, Error>.makeStream()
        async let exchange: Void = api.exchange(socket, request: sample, input: input.stream, options: options, output: output.continuation)
        // Receive audio while the input is still open.
        socket.reply(#"{"audio":"AQI=","alignment":{"chars":["a"],"charStartTimesMs":[20],"charDurationsMs":[130]}}"#)
        let chunk = try await output.stream.first { _ in true }
        #expect(chunk?.audio == Data([1, 2]))
        #expect(chunk?.alignment?.characterStartTimesSeconds == [0.02])
        #expect(chunk?.alignment?.characterEndTimesSeconds == [0.15])
        input.continuation.yield(.init("Second ", flush: true, tryTriggerGeneration: true))
        input.continuation.finish()
        try await exchange
        let messages = socket.sent.withLock { $0 }
        let frames = try messages.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:] }
        try #require(frames.count == 4)
        #expect(frames.compactMap { $0["text"] as? String } == [" ", "First ", "Second ", ""])
        let initFrame = try #require(frames.first)
        #expect(initFrame["xi-api-key"] == nil)
        #expect((initFrame["generation_config"] as? [String: [Int]])?["chunk_length_schedule"] == [50, 100])
        #expect((initFrame["voice_settings"] as? [String: Double])?["speed"] == 0.8)
        #expect((initFrame["pronunciation_dictionary_locators"] as? [[String: String]])?.first?["version_id"] == "v")
        #expect(frames[2]["flush"] as? Bool == true)
        #expect(frames[2]["try_trigger_generation"] as? Bool == true)
        #expect(socket.closed.withLock { $0 })
    }

    @Test(arguments: [#"{"error":"bad","message":"invalid"}"#, #"{"audio":"?"}"#, "{}",
                      #"{"audio":"AQ==","alignment":{"chars":["a"],"charStartTimesMs":[],"charDurationsMs":[1]}}"#])
    func `receiver failure`(_ frame: String) async {
        let socket = FakeSocket()
        socket.reply(frame)
        let input = AsyncThrowingStream<ElevenLabsTextChunk, Error>.makeStream()
        let output = AsyncThrowingStream<ElevenLabsTimedAudio, Error>.makeStream()
        await #expect(throws: Error.self) {
            try await api.exchange(socket, request: request, input: input.stream, options: .init(), output: output.continuation)
        }
        #expect(socket.closed.withLock { $0 })
    }

    @Test func `cancellation unblocks both directions`() async throws {
        let socket = FakeSocket()
        let input = AsyncThrowingStream<ElevenLabsTextChunk, Error>.makeStream()
        let output = AsyncThrowingStream<ElevenLabsTimedAudio, Error>.makeStream()
        let exchange = Task {
            try await api.exchange(socket, request: request, input: input.stream, options: .init(), output: output.continuation)
        }
        socket.reply(#"{"audio":"AQI="}"#)
        _ = try await output.stream.first { _ in true }
        exchange.cancel()
        await #expect(throws: CancellationError.self) { try await exchange.value }
        #expect(socket.closed.withLock { $0 })
    }

    @Test func `input failure`() async {
        let socket = FakeSocket()
        let input = AsyncThrowingStream<ElevenLabsTextChunk, Error>.makeStream()
        let output = AsyncThrowingStream<ElevenLabsTimedAudio, Error>.makeStream()
        input.continuation.finish(throwing: URLError(.cancelled))
        await #expect(throws: URLError.self) {
            try await api.exchange(socket, request: request, input: input.stream, options: .init(), output: output.continuation)
        }
        #expect(socket.closed.withLock { $0 })
    }
}
