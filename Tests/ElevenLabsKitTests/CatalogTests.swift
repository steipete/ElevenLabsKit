@testable import ElevenLabsKit
import Foundation
import Testing

extension ElevenLabsTTSClientNetworkingTests {
    @Test(arguments: ["", " \t\n"])
    func `blank selectors`(_ blank: String) async throws {
        let api = try client()
        let filter = URLQueryItem(name: "language", value: blank)
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.searchVoices(search: blank) }
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.searchVoices(nextPageToken: blank) }
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.sharedVoices(search: blank) }
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.pronunciationDictionaries(cursor: blank) }
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.searchVoices(filters: [filter]) }
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.sharedVoices(filters: [filter]) }
        await #expect(throws: ElevenLabsInvalidRequest.self) {
            try await api.pronunciationDictionaries(filters: [.init(name: "owner_id", value: nil)])
        }
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.voice(voiceId: blank) }
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.voiceSettings(voiceId: blank) }
        #expect(URLProtocolStub.requests.isEmpty)

        let speech = ElevenLabsTTSRequest(text: "Hi")
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.synthesisRequest(blank, speech) }
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.socketRequest(blank, speech, .init()) }
        for request in [ElevenLabsTTSRequest(text: "Hi", modelId: blank), .init(text: "Hi", outputFormat: blank)] {
            #expect(throws: ElevenLabsInvalidRequest.self) { try api.synthesisRequest("v", request) }
            #expect(throws: ElevenLabsInvalidRequest.self) { try api.socketRequest("v", request, .init()) }
        }
    }

    @Test func `paginated voice catalog`() async throws {
        let one = #"{"voices":[{"voice_id":"A","labels":{"use_case":"reading"}}],"has_more":true,"next_page_token":"page=+/2","total_count":1}"#
        let two = #"{"voices":[{"voice_id":"B"}],"has_more":false}"#
        let api = try client(.json(one), .json(two), .json(two))
        let voices = try await api.listVoices()
        #expect(voices.map(\.voiceId) == ["A", "B"])
        #expect(voices.first?.labels?["use_case"] == "reading")
        _ = try await api.searchVoices(search: "A & B", filters: [
            .init(name: "language", value: "en"), .init(name: "language", value: "fil")
        ])
        let sent = URLProtocolStub.requests
        try #require(sent.count == 3)
        #expect(sent.allSatisfy { $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "xi-api-key") == "fixture" })
        #expect(sent[1].url?.query?.contains("next_page_token=page%3D%2B/2") == true)
        #expect(sent[2].url?.query?.contains("language=en&language=fil") == true)
        #expect(sent[2].url?.query?.contains("search=A%20%26%20B") == true)
        let loop = try client(.json(one), .json(one))
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await loop.listVoices() }
    }

    @Test func `discovery and detail`() async throws {
        let api = try client(
            .json(#"{"voice_id":"A","category":"premade","settings":{"speed":1,"similarity_boost":0.4}}"#),
            .json(#"{"speed":0.9,"similarity_boost":0.6,"use_speaker_boost":false}"#),
            .json(#"{"voices":[{"voice_id":"B","public_owner_id":"owner","language":"en"}],"has_more":true}"#),
            .json(#"{"tier":"test","status":"active","character_count":11,"character_limit":500,"next_character_count_reset_unix":123}"#),
            .json(#"{"pronunciation_dictionaries":[{"id":"abc","latest_version_id":"v","name":"A"}],"has_more":true,"next_cursor":"next"}"#),
            .json(#"{"filter_presets":[{"filter_preset_id":"phone","name":"Phone"}],"environments":[],"background_noises":[]}"#)
        )
        let voice = try await api.voice(voiceId: "A")
        #expect(voice.settings?.similarityBoost == 0.4)
        let settings = try await api.voiceSettings(voiceId: "A")
        #expect(settings.similarityBoost == 0.6)
        #expect(settings.useSpeakerBoost == false)
        let shared = try await api.sharedVoices(search: "abc", page: 2)
        #expect(shared.voices.first?.publicOwnerId == "owner")
        let subscription = try await api.subscription()
        #expect(subscription.characterLimit == 500)
        let page = try await api.pronunciationDictionaries(cursor: "x")
        #expect(page.pronunciationDictionaries.first?.latestVersionId == "v")
        #expect(try await api.audioEffectsCatalog().filterPresets.first?.filterPresetId == "phone")
        let urls = URLProtocolStub.requests.compactMap(\.url)
        #expect(urls.map(\.path) == ["/v1/voices/A", "/v1/voices/A/settings", "/v1/shared-voices", "/v1/user/subscription",
                                     "/v1/pronunciation-dictionaries", "/v1/audio-effects/catalog"])
        #expect(urls.first?.query == nil)
        #expect(urls[2].query?.contains("page=2") == true)
        #expect(urls[4].query?.contains("cursor=x") == true)
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.voice(voiceId: "../voices") }
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.searchVoices(pageSize: 101) }
        await #expect(throws: ElevenLabsInvalidRequest.self) { try await api.sharedVoices(page: -1) }
    }

    @Test func `model limits from catalog`() async throws {
        let model = #"[{"model_id":"future","name":"Next","can_do_text_to_speech":true,"can_use_style":false,"can_use_speaker_boost":true,"maximum_text_length_per_request":2,"languages":[{"language_id":"yue","name":"Cantonese"}]}]"#
        var api = try client(.json(model))
        api.models = try await api.listModels()
        #expect(URLProtocolStub.requests.first?.url?.path == "/v1/models")
        var sample = ElevenLabsTTSRequest(text: "ok", modelId: "future", language: "YUE")
        _ = try api.synthesisRequest("v", sample)
        sample.text = "e\u{301}x"
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.synthesisRequest("v", sample) }
        sample.text = "ok"
        sample.language = "fr"
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.synthesisRequest("v", sample) }
        sample.language = nil
        sample.style = 0.1
        #expect(throws: ElevenLabsInvalidRequest.self) { try api.synthesisRequest("v", sample) }
    }
}

extension URLProtocolStub.Stub {
    static func json(_ body: String) -> Self {
        .http(200, Data(body.utf8), type: "application/json")
    }
}
