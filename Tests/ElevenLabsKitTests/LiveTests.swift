import ElevenLabsKit
import Foundation
import os
import Testing

@Suite(.serialized, .enabled(
    if: ProcessInfo.processInfo.environment["ELEVENLABS_LIVE_TESTS"] == "1" &&
        ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"]?.isEmpty == false
))
struct LiveTests {
    private let client = ElevenLabsTTSClient(apiKey: ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"] ?? "")

    private func testVoiceId() async throws -> String {
        if let id = ProcessInfo.processInfo.environment["ELEVENLABS_VOICE_ID"], !id.isEmpty { return id }
        let voices = try await client.listVoices()
        let id = voices.first { $0.category == "premade" }?.voiceId ?? voices.first?.voiceId
        return try #require(id, "Add a voice or set ELEVENLABS_VOICE_ID.")
    }

    @Test func `published formats`() async throws {
        let url = try #require(URL(string: "https://api.elevenlabs.io/openapi.json"))
        let (data, _) = try await URLSession.shared.data(from: url)
        let spec = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let paths = try #require(spec?["paths"] as? [String: Any])
        for suffix in ["", "/stream", "/with-timestamps", "/stream/with-timestamps"] {
            let path = paths["/v1/text-to-speech/{voice_id}" + suffix] as? [String: Any]
            let post = path?["post"] as? [String: Any]
            let params = try #require(post?["parameters"] as? [[String: Any]])
            let schema = params.first { $0["name"] as? String == "output_format" }?["schema"] as? [String: Any]
            let formats = try #require(schema?["enum"] as? [String])
            let expected = suffix.hasPrefix("/stream") ? ElevenLabsTTSClient.streamingOutputFormats : ElevenLabsTTSClient.outputFormats
            #expect(formats.sorted() == expected)
        }
    }

    @Test func discovery() async throws {
        let id = try await testVoiceId()
        let voice = try await client.voice(voiceId: id)
        #expect(voice.voiceId == id)
        _ = try await client.voiceSettings(voiceId: id)
        let page = try await client.searchVoices(search: voice.name)
        #expect(!page.voices.isEmpty)
        let shared = try await client.sharedVoices(pageSize: 1)
        #expect(!shared.voices.isEmpty)
        let plan = try await client.subscription()
        #expect(plan.characterLimit >= 0)
        _ = try await client.pronunciationDictionaries(pageSize: 1)
        let effects = try await client.audioEffectsCatalog()
        #expect(!effects.filterPresets.isEmpty)
    }

    @Test func synthesis() async throws {
        let voice = try await testVoiceId()
        var client = client
        client.models = try await client.listModels()
        let lastId = OSAllocatedUnfairLock<String?>(initialState: nil)
        client.onResponse = { metadata in
            lastId.withLock { $0 = metadata.requestId }
            print("HTTP \(metadata.statusCode) cost \(metadata.characterCost ?? -1) concurrency \(metadata.currentConcurrentRequests ?? -1)/\(metadata.maximumConcurrentRequests ?? -1)")
        }
        var request = ElevenLabsTTSRequest(
            text: "Hi.", modelId: "eleven_multilingual_v2", outputFormat: "mp3_44100_128",
            speed: 1, stability: 0.5, similarity: 0.7, style: 0, speakerBoost: false, seed: 42, normalize: "auto"
        )
        request.previousText = "Hello."
        request.nextText = "Bye."
        let audio = try await client.synthesizeWithHardTimeout(voiceId: voice, request: request, hardTimeoutSeconds: 45)
        #expect(!audio.isEmpty)
        let id = try #require(lastId.withLock { $0 })
        request.previousRequestIds = [id]
        request.previousText = nil
        request.nextText = nil
        request.outputFormat = "pcm_24000"
        let stream = client.streamSynthesize(voiceId: voice, request: request)
        let pcm = try await stream.reduce(into: Data()) { $0.append($1) }
        #expect(!pcm.isEmpty && pcm.count.isMultiple(of: 2))

        request = .init(text: "Hi.", modelId: "eleven_flash_v2_5", outputFormat: "ulaw_8000", language: "en")
        let timed = try await client.synthesizeWithTimestamps(voiceId: voice, request: request)
        #expect(!timed.audio.isEmpty)
        #expect(timed.alignment?.characters.isEmpty == false)
        request.outputFormat = "alaw_8000"
        var received = false
        for try await chunk in client.streamSynthesizeWithTimestamps(voiceId: voice, request: request) {
            if !chunk.audio.isEmpty, chunk.normalizedAlignment != nil { received = true }
        }
        #expect(received)
    }

    @Test(arguments: [
        ("eleven_v4", "wav_24000"), ("eleven_v4_turbo", "opus_48000_64"),
        ("eleven_v3", "mp3_44100_128"), ("eleven_v3_conversational", "mp3_44100_128"), ("eleven_flash_v2", "pcm_16000")
    ])
    func models(model: String, format: String) async throws {
        let id = try await testVoiceId()
        var request = ElevenLabsTTSRequest(text: "Hi.", modelId: model, outputFormat: format, stability: 0.5, similarity: 0.75)
        if model == "eleven_v4" {
            request.audioEffects = .init()
            request.audioEffects?.distance = 0.1
        }
        let data = try await client.synthesize(voiceId: id, request: request)
        #expect(!data.isEmpty)
        if format.hasPrefix("wav") { #expect(data.starts(with: "RIFF".utf8)) }
        if format.hasPrefix("opus") { #expect(data.starts(with: "OggS".utf8)) }
    }

    @Test func `web socket`() async throws {
        let voice = try await testVoiceId()
        let request = ElevenLabsTTSRequest(text: "", modelId: "eleven_flash_v2_5", outputFormat: "pcm_16000", stability: 0.5, seed: 1, language: "en")
        let input = AsyncThrowingStream<ElevenLabsTextChunk, Error>.makeStream()
        var options = ElevenLabsSocketOptions()
        options.syncAlignment = true
        let audio = client.streamInput(voiceId: voice, request: request, input: input.stream, options: options)
        input.continuation.yield(.init("Hello"))
        input.continuation.yield(.init("there.", flush: true))
        input.continuation.finish()
        var bytes = 0
        var aligned = false
        for try await chunk in audio {
            bytes += chunk.audio.count
            aligned = aligned || chunk.alignment != nil || chunk.normalizedAlignment != nil
        }
        #expect(bytes > 0 && bytes.isMultiple(of: 2))
        #expect(aligned)
    }
}
