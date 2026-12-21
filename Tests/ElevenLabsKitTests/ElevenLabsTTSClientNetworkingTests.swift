@testable import ElevenLabsKit
import Foundation
import os
import Testing

@Suite(.serialized) struct ElevenLabsTTSClientNetworkingTests {
    private let request = ElevenLabsTTSRequest(text: "hi")
    private let sleeps = OSAllocatedUnfairLock(initialState: [TimeInterval]())

    func client(_ stubs: URLProtocolStub.Stub...) throws -> ElevenLabsTTSClient {
        try ElevenLabsTTSClient(
            apiKey: "fixture",
            baseUrl: #require(URL(string: "https://example.invalid")),
            urlSession: URLProtocolStub.session(stubs),
            sleep: { [sleeps] seconds in sleeps.withLock { $0.append(seconds) } }
        )
    }

    @Test func `fetch sends the format in the query and defaults to MPEG`() async throws {
        let audio = Data([1, 2, 3])
        let client = try client(.http(200, audio), .http(200, audio))
        var mp3 = request
        mp3.outputFormat = "mp3_44100_128"
        #expect(try await client.synthesize(voiceId: "voice", request: mp3) == audio)
        #expect(try await client.synthesize(voiceId: "voice", request: request) == audio)
        let sent = URLProtocolStub.requests
        try #require(sent.count == 2)
        #expect(sent[0].url?.absoluteString == "https://example.invalid/v1/text-to-speech/voice?output_format=mp3_44100_128")
        #expect(sent[1].url?.query == nil)
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Accept") == "audio/mpeg" })
    }

    @Test func `hard timeout permits request to finish first`() async throws {
        let client = ElevenLabsTTSClient(apiKey: "fixture", urlSession: URLProtocolStub.session([.http(200, Data([1]))]))
        let data = try await client.synthesizeWithHardTimeout(voiceId: "voice", request: request, hardTimeoutSeconds: 10)
        #expect(data == Data([1]))
    }

    @Test func `hard timeout rejects invalid duration`() async throws {
        let client = try client()
        await #expect(throws: Error.self) {
            try await client.synthesizeWithHardTimeout(voiceId: "voice", request: request, hardTimeoutSeconds: 0)
        }
        #expect(URLProtocolStub.requests.isEmpty)
    }

    @Test func `server and transport retries share a budget and honor Retry-After`() async throws {
        let client = try client(.http(500, Data()), .http(429, Data(), retryAfter: "2"), .http(200, Data([3])))
        #expect(try await client.synthesize(voiceId: "voice", request: request) == Data([3]))
        #expect(sleeps.withLock { $0 } == [0.25, 2])
    }

    @Test func `third failure is surfaced without another delay`() async throws {
        let client = try client(.failure(.timedOut), .http(503, Data()), .http(502, Data("offline".utf8)))
        await #expect {
            try await client.synthesize(voiceId: "voice", request: request)
        } throws: { error in
            (error as NSError).code == 502 && error.localizedDescription.contains("offline")
        }
        #expect(sleeps.withLock { $0 } == [0.25, 0.75])
        #expect(URLProtocolStub.requests.count == 3)
    }

    @Test(arguments: [
        URLProtocolStub.Stub.http(400, Data(), type: "application/json"),
        .failure(.cancelled),
        .http(200, Data("not audio".utf8), type: "text/plain")
    ])
    func `client errors, cancellation and non-audio responses do not retry`(_ stub: URLProtocolStub.Stub) async throws {
        let client = try client(stub)
        await #expect(throws: Error.self) { try await client.synthesize(voiceId: "voice", request: request) }
        #expect(URLProtocolStub.requests.count == 1)
        #expect(sleeps.withLock { $0.isEmpty })
    }

    @Test func `PCM accepts octet streams`() async throws {
        let samples = Data(repeating: 0, count: 4)
        let client = try client(.http(200, samples, type: "application/octet-stream"))
        let request = ElevenLabsTTSRequest(text: "hi", outputFormat: "pcm_44100")
        #expect(try await client.synthesize(voiceId: "voice", request: request) == samples)
        #expect(URLProtocolStub.requests.first?.value(forHTTPHeaderField: "Accept") == "audio/pcm")
    }

    @Test func `list voices decodes optional names`() async throws {
        let body = Data(#"{"voices":[{"voice_id":"v1","name":"A"},{"voice_id":"v2"}]}"#.utf8)
        let voices = try await client(.http(200, body, type: "application/json")).listVoices()
        #expect(voices.map(\.voiceId) == ["v1", "v2"])
        #expect(URLProtocolStub.requests.first?.url?.path == "/v2/voices")
        #expect(voices.map(\.name) == ["A", nil])
    }

    @Test func `streaming omits deprecated latency and preserves all bytes`() async throws {
        let data = Data(repeating: 0x7F, count: 10000)
        let client = try client(.http(200, data))
        let request = ElevenLabsTTSRequest(text: "hi", outputFormat: "mp3_44100_128", latencyTier: 4)
        var chunks: [Data] = []
        for try await chunk in client.streamSynthesize(voiceId: "voice", request: request) {
            chunks.append(chunk)
        }
        let sent = try #require(URLProtocolStub.requests.first)
        #expect(sent.url?.absoluteString == "https://example.invalid/v1/text-to-speech/voice/stream?output_format=mp3_44100_128")
        #expect(sent.value(forHTTPHeaderField: "Accept") == "audio/mpeg")
        #expect(chunks.map(\.count) == [2048, 2048, 2048, 2048, 1808])
        #expect(Data(chunks.joined()) == data)
    }

    @Test func `unspecified streaming format leaves Accept unset`() async throws {
        let client = try client(.http(200, Data([1])))
        let stream = client.streamSynthesize(voiceId: "voice", request: request)
        #expect(try await stream.first { _ in true } == Data([1]))
        let sent = try #require(URLProtocolStub.requests.first)
        #expect(sent.value(forHTTPHeaderField: "Accept") == nil)
    }

    @Test func `lost connection does not replay new synthesis calls`() async throws {
        let api = try client(.failure(.networkConnectionLost), .failure(.timedOut), .failure(.timedOut))
        await #expect(throws: URLError.self) {
            for try await _ in api.streamSynthesize(voiceId: "v", request: request) {}
        }
        await #expect(throws: URLError.self) {
            for try await _ in api.streamSynthesizeWithTimestamps(voiceId: "v", request: request) {}
        }
        await #expect(throws: URLError.self) { try await api.synthesizeWithTimestamps(voiceId: "v", request: request) }
        #expect(URLProtocolStub.requests.count == 3)
        #expect(sleeps.withLock { $0.isEmpty })
    }
}
