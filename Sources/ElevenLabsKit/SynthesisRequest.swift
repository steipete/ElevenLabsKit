import Foundation

/// Request payload for text-to-speech synthesis.
public struct ElevenLabsTTSRequest: Sendable {
    /// Text to synthesize.
    public var text: String
    /// Model ID (e.g. `eleven_v3`).
    public var modelId: String?
    /// Output format (e.g. `mp3_44100_128`, `pcm_44100`).
    public var outputFormat: String?
    /// Speed multiplier (0.7–1.2).
    public var speed: Double?
    /// Stability control (0–1). v3 supports 0, 0.5, 1.
    public var stability: Double?
    /// Similarity boost (0–1).
    public var similarity: Double?
    /// Style amount (0–1).
    public var style: Double?
    /// Toggle speaker boost (model dependent).
    public var speakerBoost: Bool?
    /// Optional seed for repeatability.
    public var seed: UInt32?
    /// Text normalization mode (`auto`, `on`, `off`).
    public var normalize: String?
    /// Language code (ISO 639-1).
    public var language: String?
    @available(*, deprecated, message: "ElevenLabs deprecated latency optimization. Select a low-latency model instead.")
    public var latencyTier: Int? {
        get { legacyLatencyTier }
        set { legacyLatencyTier = newValue }
    }

    var legacyLatencyTier: Int?
    public var previousText: String?
    public var nextText: String?
    public var previousRequestIds: [String]?
    public var nextRequestIds: [String]?
    public var pronunciationDictionaryLocators: [DictionaryLocator]?
    public var enableLogging: Bool?
    public var usePvcAsIvc: Bool?
    public var cloneStrength: Double?
    public var audioEffects: AudioEffects?

    public struct DictionaryLocator: Encodable, Sendable {
        public let pronunciationDictionaryId: String
        public let versionId: String?

        public init(pronunciationDictionaryId: String, versionId: String? = nil) {
            self.pronunciationDictionaryId = pronunciationDictionaryId
            self.versionId = versionId
        }
    }

    public struct AudioEffects: Encodable, Sendable {
        public var filterPresetId: String?
        public var distance: Double?
        public var environmentId: String?
        public var backgroundNoiseId: String?
        public var sendLevel: Double?
        public var pan: Double?

        public init() {}
    }

    public init(
        text: String,
        modelId: String? = nil,
        outputFormat: String? = nil,
        speed: Double? = nil,
        stability: Double? = nil,
        similarity: Double? = nil,
        style: Double? = nil,
        speakerBoost: Bool? = nil,
        seed: UInt32? = nil,
        normalize: String? = nil,
        language: String? = nil,
        latencyTier: Int? = nil
    ) {
        self.text = text
        self.modelId = modelId
        self.outputFormat = outputFormat
        self.speed = speed
        self.stability = stability
        self.similarity = similarity
        self.style = style
        self.speakerBoost = speakerBoost
        self.seed = seed
        self.normalize = normalize
        self.language = language
        self.legacyLatencyTier = latencyTier
    }
}

public struct ElevenLabsInvalidRequest: LocalizedError, Sendable {
    public let errorDescription: String?
    init(_ message: String) { self.errorDescription = message }
}

extension ElevenLabsTTSRequest {
    var model: String? { modelId?.trimmed }
    var format: String? { outputFormat?.trimmed }

    struct Settings: Encodable {
        let speed, stability, similarityBoost, style, cloneStrength: Double?
        let useSpeakerBoost: Bool?
    }

    var settings: Settings? {
        guard speed != nil || stability != nil || similarity != nil || style != nil ||
            cloneStrength != nil || speakerBoost != nil else { return nil }
        return Settings(
            speed: speed,
            stability: stability,
            similarityBoost: similarity,
            style: style,
            cloneStrength: cloneStrength,
            useSpeakerBoost: speakerBoost
        )
    }

    func body() throws -> Data {
        struct Body: Encodable {
            let text: String
            let modelId, languageCode, applyTextNormalization: String?
            let voiceSettings: Settings?
            let seed: UInt32?
            let previousText, nextText: String?
            let previousRequestIds, nextRequestIds: [String]?
            let pronunciationDictionaryLocators: [DictionaryLocator]?
            let usePvcAsIvc: Bool?
            let audioEffects: AudioEffects?
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try encoder.encode(Body(
            text: text, modelId: model, languageCode: language?.trimmed?.lowercased(),
            applyTextNormalization: normalize?.trimmed?.lowercased(), voiceSettings: settings, seed: seed,
            previousText: previousText, nextText: nextText, previousRequestIds: previousRequestIds,
            nextRequestIds: nextRequestIds, pronunciationDictionaryLocators: pronunciationDictionaryLocators,
            usePvcAsIvc: usePvcAsIvc, audioEffects: audioEffects
        ))
    }

    /// Supply the matching model from listModels() for current limits and capability checks.
    public func validate(for descriptor: ElevenLabsModel? = nil) throws {
        guard text.trimmed != nil else { throw ElevenLabsInvalidRequest("Missing synthesis text.") }
        try validateOptions(for: descriptor)
    }

    func validateOptions(for descriptor: ElevenLabsModel?) throws {
        try validateOptions()
        if let descriptor {
            guard descriptor.modelId == (model ?? "eleven_multilingual_v2"), descriptor.canDoTextToSpeech else {
                throw ElevenLabsInvalidRequest("Expected a matching text-to-speech model.")
            }
            guard text.unicodeScalars.count <= descriptor.maximumTextLengthPerRequest else {
                throw ElevenLabsInvalidRequest("Text exceeds \(descriptor.maximumTextLengthPerRequest) characters.")
            }
            if let language = language?.trimmed?.lowercased(), !descriptor.languages.contains(where: { $0.languageId == language }) {
                throw ElevenLabsInvalidRequest("Language unavailable for this model.")
            }
            if style != nil && !descriptor.canUseStyle || speakerBoost != nil && !descriptor.canUseSpeakerBoost {
                throw ElevenLabsInvalidRequest("Style or speaker boost unavailable for this model.")
            }
        }
    }

    func validateStreamingFormat() throws {
        if format?.hasPrefix("wav_") == true {
            throw ElevenLabsInvalidRequest("Native WAV requires non-streaming synthesis. Stream PCM or fetch WAV.")
        }
    }

    private func validateOptions() throws {
        if modelId != nil, model == nil { throw ElevenLabsInvalidRequest("Missing model ID.") }
        if outputFormat != nil, format == nil { throw ElevenLabsInvalidRequest("Missing output format.") }
        if let speed, TalkTTSValidation.resolveSpeed(speed: speed, rateWPM: nil) == nil {
            throw ElevenLabsInvalidRequest("Speed must be 0.7...1.2.")
        }
        if let stability, TalkTTSValidation.validatedStability(stability, modelId: model) == nil {
            throw ElevenLabsInvalidRequest("Invalid stability for this model.")
        }
        for value in [similarity, style, cloneStrength, audioEffects?.distance, audioEffects?.sendLevel].compactMap(\.self) {
            guard (0...1).contains(value) else { throw ElevenLabsInvalidRequest("Setting must be 0...1.") }
        }
        if let language, ElevenLabsTTSClient.validatedLanguage(language) == nil {
            throw ElevenLabsInvalidRequest("Expected a two- or three-letter language code.")
        }
        if let normalize, ElevenLabsTTSClient.validatedNormalize(normalize) == nil {
            throw ElevenLabsInvalidRequest("Normalization must be auto, on, or off.")
        }
        if let model, model == "eleven_v4" || model == "eleven_v4_turbo" {
            guard speed == nil, style == nil, speakerBoost == nil else {
                throw ElevenLabsInvalidRequest("Use stability and similarity for v4.")
            }
        }
        let counts = [previousRequestIds?.count, nextRequestIds?.count, pronunciationDictionaryLocators?.count]
        guard counts.allSatisfy({ ($0 ?? 0) <= 3 }) else {
            throw ElevenLabsInvalidRequest("Use up to three dictionaries and three request IDs per direction.")
        }
        if previousRequestIds?.isEmpty == false || nextRequestIds?.isEmpty == false,
           enableLogging == false || model == "eleven_v3"
        {
            throw ElevenLabsInvalidRequest("Request stitching requires logging and a compatible model.")
        }
        if let effects = audioEffects {
            guard (-1...1).contains(effects.pan ?? 0) else { throw ElevenLabsInvalidRequest("Pan must be -1...1.") }
            let stereo = (effects.pan ?? 0) != 0 || (effects.environmentId != nil && (effects.sendLevel ?? 1) > 0)
            if stereo, let format, ["pcm_", "alaw_", "ulaw_"].contains(where: format.hasPrefix) {
                throw ElevenLabsInvalidRequest("Stereo effects require MP3, WAV or Opus.")
            }
        }
    }
}

extension String {
    var trimmed: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

public extension ElevenLabsTTSClient {
    static let outputFormats: [String] = {
        let rates = [8000, 16000, 22050, 24000, 32000, 44100, 48000]
        let bitrates = [32, 64, 96, 128, 192]
        var formats = ["alaw_8000", "ulaw_8000", "mp3_22050_32", "mp3_24000_48"]
        formats += rates.flatMap { ["pcm_\($0)", "wav_\($0)"] }
        formats += bitrates.flatMap { ["mp3_44100_\($0)", "opus_48000_\($0)"] }
        return formats.sorted()
    }()

    static let streamingOutputFormats = outputFormats.filter { !$0.hasPrefix("wav_") }

    static func validatedOutputFormat(_ value: String?) -> String? {
        guard let id = value?.trimmed, outputFormats.contains(id) else { return nil }
        return id
    }

    static func validatedLanguage(_ value: String?) -> String? {
        guard let code = value?.trimmed?.lowercased(), (2...3).contains(code.utf8.count),
              code.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        return code
    }

    static func validatedNormalize(_ value: String?) -> String? {
        guard let mode = value?.trimmed?.lowercased(), ["auto", "on", "off"].contains(mode) else { return nil }
        return mode
    }
}
