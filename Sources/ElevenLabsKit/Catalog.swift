import Foundation

public struct ElevenLabsVoice: Decodable, Sendable {
    public let voiceId: String
    public let name: String?
    public let category: String?
    public let description: String?
    public let previewUrl: String?
    public let labels: [String: String]?
    public let settings: ElevenLabsVoiceSettings?
    public let highQualityBaseModelIds: [String]?
    public let publicOwnerId: String?
    public let language: String?
    public let accent: String?
    public let gender: String?
    public let age: String?
    public let useCase: String?

    /// Preserve decoding with a plain JSONDecoder for existing callers.
    enum CodingKeys: String, CodingKey {
        case voiceId = "voice_id"
        case name, category, description, labels, settings, language, accent, gender, age
        case previewUrl = "preview_url"
        case highQualityBaseModelIds = "high_quality_base_model_ids"
        case publicOwnerId = "public_owner_id"
        case useCase = "use_case"
    }
}

public struct ElevenLabsVoicePage: Decodable, Sendable {
    public let voices: [ElevenLabsVoice]
    public let hasMore: Bool?
    public let nextPageToken: String?
    public let totalCount: Int?
    public let lastSortId: String?

    enum CodingKeys: String, CodingKey {
        case voices
        case hasMore = "has_more"
        case nextPageToken = "next_page_token"
        case totalCount = "total_count"
        case lastSortId = "last_sort_id"
    }
}

public struct ElevenLabsModel: Decodable, Sendable {
    public let modelId: String
    public let name: String
    public let canDoTextToSpeech: Bool
    public let canUseStyle: Bool
    public let canUseSpeakerBoost: Bool
    public let maximumTextLengthPerRequest: Int
    public let languages: [Language]
    public let concurrencyGroup: String?

    public struct Language: Decodable, Sendable {
        public let languageId: String
        public let name: String
    }
}

public struct ElevenLabsSubscription: Decodable, Sendable {
    public let tier: String
    public let status: String
    public let characterCount: Int
    public let characterLimit: Int
    public let nextCharacterCountResetUnix: Int?
}

public struct ElevenLabsDictionaryPage: Decodable, Sendable {
    public let pronunciationDictionaries: [DictionaryInfo]
    public let nextCursor: String?
    public let hasMore: Bool

    public struct DictionaryInfo: Decodable, Sendable {
        public let id: String
        public let name: String
        public let latestVersionId: String
    }
}

public struct ElevenLabsEffectsCatalog: Decodable, Sendable {
    public let filterPresets: [Filter]
    public let environments: [Environment]
    public let backgroundNoises: [Noise]

    public struct Filter: Decodable, Sendable {
        public let filterPresetId: String
        public let name: String
        public let description: String?
    }

    public struct Environment: Decodable, Sendable {
        public let environmentId: String
        public let name: String
        public let description: String?
    }

    public struct Noise: Decodable, Sendable {
        public let backgroundNoiseId: String
        public let name: String
        public let description: String?
    }
}

public extension ElevenLabsTTSClient {
    func listVoices() async throws -> [ElevenLabsVoice] {
        var voices: [ElevenLabsVoice] = []
        var seen = Set<String>()
        var next: String?
        while true {
            let page = try await searchVoices(nextPageToken: next, pageSize: 100, filters: [
                URLQueryItem(name: "include_total_count", value: "false")
            ])
            voices += page.voices
            guard page.hasMore == true else { return voices }
            guard let token = page.nextPageToken, !token.isEmpty, seen.insert(token).inserted else {
                throw ElevenLabsInvalidRequest("Missing or repeated voice page token.")
            }
            next = token
        }
    }

    /// Additional v2 filters use the documented wire names. Repeat array items such as language.
    func searchVoices(
        search: String? = nil, nextPageToken: String? = nil, pageSize: Int = 10,
        filters: [URLQueryItem] = []
    ) async throws -> ElevenLabsVoicePage {
        try await get("v2/voices", query: pageQuery(pageSize, filters) + [
            .init(name: "search", value: search), .init(name: "next_page_token", value: nextPageToken)
        ], snakeCase: false)
    }

    func voice(voiceId: String) async throws -> ElevenLabsVoice {
        try await get("v1/voices/\(checkedVoiceId(voiceId))", snakeCase: false)
    }

    func voiceSettings(voiceId: String) async throws -> ElevenLabsVoiceSettings {
        try await get("v1/voices/\(checkedVoiceId(voiceId))/settings", snakeCase: false)
    }

    func sharedVoices(
        search: String? = nil, page: Int = 0, pageSize: Int = 30, filters: [URLQueryItem] = []
    ) async throws -> ElevenLabsVoicePage {
        guard page >= 0 else { throw ElevenLabsInvalidRequest("Page must be non-negative.") }
        return try await get("v1/shared-voices", query: pageQuery(pageSize, filters) + [
            .init(name: "search", value: search), .init(name: "page", value: String(page))
        ], snakeCase: false)
    }

    func listModels() async throws -> [ElevenLabsModel] {
        try await get("v1/models")
    }

    func subscription() async throws -> ElevenLabsSubscription {
        try await get("v1/user/subscription")
    }

    func audioEffectsCatalog() async throws -> ElevenLabsEffectsCatalog {
        try await get("v1/audio-effects/catalog")
    }

    func pronunciationDictionaries(
        cursor: String? = nil, pageSize: Int = 30, filters: [URLQueryItem] = []
    ) async throws -> ElevenLabsDictionaryPage {
        try await get("v1/pronunciation-dictionaries", query: pageQuery(pageSize, filters) + [
            .init(name: "cursor", value: cursor)
        ])
    }

    private func pageQuery(_ size: Int, _ filters: [URLQueryItem]) throws -> [URLQueryItem] {
        guard (1...100).contains(size) else { throw ElevenLabsInvalidRequest("Page size must be 1...100.") }
        guard filters.allSatisfy({ $0.name.trimmed != nil && $0.value != nil }) else {
            throw ElevenLabsInvalidRequest("Each filter requires a name and value.")
        }
        return filters + [.init(name: "page_size", value: String(size))]
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], snakeCase: Bool = true) async throws -> T {
        for item in query where item.value != nil && item.value?.trimmed == nil {
            throw ElevenLabsInvalidRequest("Missing value for \(item.name).")
        }
        var request = httpRequest(path, query: query)
        request.timeoutInterval = listVoicesTimeoutSeconds
        let data = try await fetch(request, audio: false)
        let decoder = JSONDecoder()
        if snakeCase { decoder.keyDecodingStrategy = .convertFromSnakeCase }
        return try decoder.decode(T.self, from: data)
    }
}

public struct ElevenLabsVoiceSettings: Decodable, Sendable {
    public let stability: Double?
    public let similarityBoost: Double?
    public let style: Double?
    public let speed: Double?
    public let useSpeakerBoost: Bool?
    public let cloneStrength: Double?

    enum CodingKeys: String, CodingKey {
        case stability, style, speed
        case similarityBoost = "similarity_boost"
        case useSpeakerBoost = "use_speaker_boost"
        case cloneStrength = "clone_strength"
    }
}
