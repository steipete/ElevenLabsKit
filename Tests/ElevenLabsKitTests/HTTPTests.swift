@testable import ElevenLabsKit
import Foundation
import Testing

extension ElevenLabsTTSClientNetworkingTests {
    @Test func `timestamps decode and stream`() async throws {
        let frame = #"{"audio_base64":"AQID","alignment":{"characters":["a"],"character_start_times_seconds":[0],"character_end_times_seconds":[0.25]},"normalized_alignment":null}"#
        let api = try client(.json(frame), .http(429, Data()), .json(frame + "\r\n\n" + frame), .json("{}"))
        var sample = ElevenLabsTTSRequest(text: "a", outputFormat: "wav_24000")
        let audio = try await api.synthesizeWithTimestamps(voiceId: "v", request: sample)
        #expect(audio.audio == Data([1, 2, 3]))
        #expect(audio.alignment?.characterEndTimesSeconds == [0.25])
        #expect(audio.normalizedAlignment == nil)
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.synthesisRequest("v", sample, streaming: true) }
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.synthesisRequest("v", sample, streaming: true, timestamps: true) }
        sample.outputFormat = "pcm_24000"
        let stream = api.streamSynthesizeWithTimestamps(voiceId: "v", request: sample)
        #expect(try await stream.reduce(into: Data()) { $0.append($1.audio) } == audio.audio + audio.audio)
        let sent = URLProtocolStub.requests
        #expect(sent.first?.url?.path == "/v1/text-to-speech/v/with-timestamps")
        #expect(sent.last?.url?.path == "/v1/text-to-speech/v/stream/with-timestamps")
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Accept") == "application/json" })
        await #expect(throws: DecodingError.self) {
            for try await _ in api.streamSynthesizeWithTimestamps(voiceId: "v", request: sample) {}
        }
    }

    @Test func `request context and effects`() throws {
        let api = try client()
        var sample = ElevenLabsTTSRequest(text: "Yes.", modelId: "eleven_v4", outputFormat: "wav_24000")
        sample.enableLogging = true
        sample.previousText = "Can I?"
        sample.nextText = "Please."
        sample.previousRequestIds = ["a"]
        sample.nextRequestIds = ["b"]
        sample.pronunciationDictionaryLocators = [.init(pronunciationDictionaryId: "d", versionId: "v")]
        sample.cloneStrength = 0.5
        sample.usePvcAsIvc = false
        sample.audioEffects = .init()
        sample.audioEffects?.pan = -1
        sample.audioEffects?.environmentId = "hall"
        let sent = try api.synthesisRequest("A", sample)
        #expect(sent.url?.query == "output_format=wav_24000&enable_logging=true")
        #expect(sent.httpMethod == "POST")
        #expect(sent.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let data = try #require(sent.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
        let expected: NSDictionary = [
            "text": "Yes.", "model_id": "eleven_v4", "previous_text": "Can I?", "next_text": "Please.",
            "previous_request_ids": ["a"], "next_request_ids": ["b"], "voice_settings": ["clone_strength": 0.5],
            "pronunciation_dictionary_locators": [["pronunciation_dictionary_id": "d", "version_id": "v"]],
            "use_pvc_as_ivc": false, "audio_effects": ["pan": -1, "environment_id": "hall"]
        ]
        #expect(body == expected)
    }

    @Test func `invalid options`() throws {
        var sample = ElevenLabsTTSRequest(text: "OK", modelId: "eleven_v4", speed: 1)
        #expect(throws: ElevenLabsInvalidRequest.self) { try sample.validate() }
        sample.speed = nil
        sample.previousRequestIds = ["a"]
        sample.enableLogging = false
        #expect(throws: ElevenLabsInvalidRequest.self) { try sample.validate() }
        sample.enableLogging = true
        sample.modelId = "eleven_v3"
        #expect(throws: ElevenLabsInvalidRequest.self) { try sample.validate() }
        sample = .init(text: "OK", outputFormat: "pcm_16000")
        sample.audioEffects = .init()
        sample.audioEffects?.environmentId = "hall"
        #expect(throws: ElevenLabsInvalidRequest.self) { try sample.validate() }
        sample.audioEffects?.sendLevel = 0
        try sample.validate()
        sample.nextRequestIds = ["a", "b", "c", "d"]
        #expect(throws: ElevenLabsInvalidRequest.self) { try sample.validate() }
        sample.nextRequestIds = nil
        sample.pronunciationDictionaryLocators = Array(repeating: .init(pronunciationDictionaryId: "x"), count: 4)
        #expect(throws: ElevenLabsInvalidRequest.self) { try sample.validate() }
    }

    @Test func `provider error and metadata`() async throws {
        let body = Data(#"{"detail":{"request_id":"abc","type":"validation_error","code":"bad_format","param":"output_format","message":"Unsupported"}}"#.utf8)
        let api = try client(.http(400, body, type: "application/json"))
        do {
            for try await _ in api.streamSynthesize(voiceId: "v", request: .init(text: "ok")) {}
            Issue.record("Expected the stream to fail.")
        } catch let error as ElevenLabsAPIError {
            #expect((error as NSError).code == 400)
            #expect(error.code == "bad_format")
            #expect(error.type == "validation_error")
            #expect(error.param == "output_format")
            #expect(error.requestId == "abc")
            #expect(error.message == "Unsupported")
        }
        let url = try #require(URL(string: "https://example.invalid"))
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: 422,
            httpVersion: nil,
            headerFields: [
                "request-id": "xyz", "character-cost": "1.5", "current-concurrent-requests": "1",
                "maximum-concurrent-requests": "2", "Retry-After": "Sun, 06 Nov 1994 08:49:37 GMT",
                "X-RateLimit-Remaining": "5"
            ]
        ))
        let failure = ElevenLabsAPIError(response, body: Data(#"{"detail":[{"loc":["body",0],"msg":"invalid","type":"missing"}]}"#.utf8))
        #expect(failure.message == "body.0: invalid")
        #expect(failure.requestId == "xyz")
        #expect(failure.metadata.retryAfter == 0)
        #expect(failure.metadata.rateLimitHeaders["x-ratelimit-remaining"] == "5")
        #expect(failure.metadata.currentConcurrentRequests == 1)
        #expect(failure.metadata.maximumConcurrentRequests == 2)
        #expect(failure.metadata.characterCost == 1.5)
    }

    @Test func `authentication and decoding failures`() async throws {
        let api = try client(.http(401, Data(#"{"detail":{"status":"invalid_api_key"}}"#.utf8)), .json("{}"), .json("{}"))
        await #expect {
            try await api.listVoices()
        } throws: { ($0 as? ElevenLabsAPIError)?.code == "invalid_api_key" }
        await #expect(throws: DecodingError.self) { try await api.listModels() }
        await #expect {
            for try await _ in api.streamSynthesize(voiceId: "v", request: .init(text: "ok")) {}
        } throws: { ($0 as? ElevenLabsAPIError)?.errorCode == 415 }
        #expect(URLProtocolStub.requests.count == 3)
    }
}
