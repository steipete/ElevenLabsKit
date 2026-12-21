import Foundation

public struct ElevenLabsSocketOptions: Sendable {
    public var inactivityTimeout: Int?
    public var syncAlignment: Bool?
    public var autoMode: Bool?
    public var enableSSMLParsing: Bool?
    public var chunkLengthSchedule: [Int]?

    public init() {}
}

public struct ElevenLabsTextChunk: Encodable, Sendable {
    public let text: String
    public let flush: Bool
    public let tryTriggerGeneration: Bool

    public init(_ text: String, flush: Bool = false, tryTriggerGeneration: Bool = false) {
        self.text = text.hasSuffix(" ") ? text : text + " "
        self.flush = flush
        self.tryTriggerGeneration = tryTriggerGeneration
    }
}

public struct ElevenLabsSocketError: LocalizedError, Sendable {
    public let error: String
    public let message: String?
    public var errorDescription: String? { message ?? error }
}

protocol SpeechSocket: Sendable {
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
    func cancel()
}

extension URLSessionWebSocketTask: SpeechSocket {}

extension ElevenLabsTTSClient {
    /// Send complete words or phrases. Finishing the input flushes the remaining audio.
    public func streamInput(
        voiceId: String,
        request: ElevenLabsTTSRequest,
        input: AsyncThrowingStream<ElevenLabsTextChunk, Error>,
        options: ElevenLabsSocketOptions = .init()
    ) -> AsyncThrowingStream<ElevenLabsTimedAudio, Error> {
        stream { output in
            let handshake = try socketRequest(voiceId, request, options)
            let socket = urlSession.webSocketTask(with: handshake)
            socket.resume()
            try await exchange(socket, request: request, input: input, options: options, output: output)
        }
    }

    func socketRequest(
        _ voiceId: String, _ request: ElevenLabsTTSRequest, _ options: ElevenLabsSocketOptions
    ) throws -> URLRequest {
        try request.validateStreamingFormat()
        let model = models.first { $0.modelId == (request.model ?? "eleven_multilingual_v2") }
        try request.validateOptions(for: model)
        if let modelId = request.model, ["eleven_v3", "eleven_v3_conversational", "eleven_v4", "eleven_v4_turbo"].contains(modelId) {
            throw ElevenLabsInvalidRequest("Use HTTP for this model or choose Flash for WebSocket input.")
        }
        guard request.previousText == nil, request.nextText == nil, request.previousRequestIds == nil,
              request.nextRequestIds == nil, request.audioEffects == nil, request.cloneStrength == nil,
              request.usePvcAsIvc == nil
        else {
            throw ElevenLabsInvalidRequest("Context, audio effects and clone overrides require HTTP synthesis.")
        }
        if let dictionaries = request.pronunciationDictionaryLocators,
           dictionaries.contains(where: { $0.versionId?.trimmed == nil })
        {
            throw ElevenLabsInvalidRequest("WebSocket dictionaries require a version ID.")
        }
        if let timeout = options.inactivityTimeout, !(1...180).contains(timeout) {
            throw ElevenLabsInvalidRequest("Inactivity timeout must be 1...180 seconds.")
        }
        if let schedule = options.chunkLengthSchedule, schedule.isEmpty || !schedule.allSatisfy({ (50...500).contains($0) }) {
            throw ElevenLabsInvalidRequest("Use chunk lengths of 50...500 characters.")
        }
        let query: [URLQueryItem] = [
            .init(name: "model_id", value: request.model),
            .init(name: "output_format", value: request.format),
            .init(name: "language_code", value: request.language?.trimmed?.lowercased()),
            .init(name: "apply_text_normalization", value: request.normalize?.trimmed?.lowercased()),
            .init(name: "seed", value: request.seed.map(String.init)),
            .init(name: "enable_logging", value: request.enableLogging.map(String.init)),
            .init(name: "inactivity_timeout", value: options.inactivityTimeout.map(String.init)),
            .init(name: "sync_alignment", value: options.syncAlignment.map(String.init)),
            .init(name: "auto_mode", value: options.autoMode.map(String.init)),
            .init(name: "enable_ssml_parsing", value: options.enableSSMLParsing.map(String.init))
        ]
        var handshake = try httpRequest("v1/text-to-speech/\(checkedVoiceId(voiceId))/stream-input", query: query)
        guard let url = handshake.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https" else { throw URLError(.badURL) }
        parts.scheme = "wss"
        handshake.url = parts.url
        return handshake
    }

    func exchange(
        _ socket: any SpeechSocket,
        request: ElevenLabsTTSRequest,
        input: AsyncThrowingStream<ElevenLabsTextChunk, Error>,
        options: ElevenLabsSocketOptions,
        output: AsyncThrowingStream<ElevenLabsTimedAudio, Error>.Continuation
    ) async throws {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Bool.self) { group in
                defer {
                    socket.cancel()
                    group.cancelAll()
                }
                group.addTask {
                    let config = options.chunkLengthSchedule.map { ["chunk_length_schedule": $0] }
                    try await socket.write(Initialization(
                        voiceSettings: request.settings,
                        generationConfig: config,
                        pronunciationDictionaryLocators: request.pronunciationDictionaryLocators
                    ))
                    if !request.text.isEmpty { try await socket.write(ElevenLabsTextChunk(request.text)) }
                    for try await chunk in input {
                        try Task.checkCancellation()
                        try await socket.write(chunk)
                    }
                    try Task.checkCancellation()
                    try await socket.write(["text": ""])
                    return false
                }
                group.addTask {
                    while true {
                        try Task.checkCancellation()
                        let frame = try await SocketFrame.read(socket)
                        if let audio = frame.audio {
                            try output.yield(ElevenLabsTimedAudio(
                                audio: audio,
                                alignment: frame.alignment?.seconds(),
                                normalizedAlignment: frame.normalizedAlignment?.seconds()
                            ))
                        }
                        if frame.isFinal == true { return true }
                    }
                }
                // Sending EOS only closes input. Keep reading until the server signals completion.
                while let final = try await group.next() {
                    if final { return }
                }
            }
        } onCancel: {
            socket.cancel()
        }
    }
}

private struct Initialization: Encodable {
    let text = " "
    let voiceSettings: ElevenLabsTTSRequest.Settings?
    let generationConfig: [String: [Int]]?
    let pronunciationDictionaryLocators: [ElevenLabsTTSRequest.DictionaryLocator]?
}

private extension SpeechSocket {
    func write(_ value: some Encodable) async throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(value)
        guard let text = String(data: data, encoding: .utf8) else { throw URLError(.cannotParseResponse) }
        try await send(.string(text))
    }
}

private struct SocketFrame: Decodable {
    let audio: Data?
    let alignment: Timing?
    let normalizedAlignment: Timing?
    let isFinal: Bool?
    let error: String?
    let message: String?

    static func read(_ socket: any SpeechSocket) async throws -> Self {
        let data: Data
        switch try await socket.receive() {
        case let .data(value): data = value
        case let .string(text): data = Data(text.utf8)
        @unknown default: throw URLError(.cannotParseResponse)
        }
        let frame = try JSONDecoder().decode(Self.self, from: data)
        if let error = frame.error ?? frame.message { throw ElevenLabsSocketError(error: error, message: frame.message) }
        guard frame.audio != nil || frame.isFinal == true else { throw URLError(.cannotParseResponse) }
        return frame
    }

    struct Timing: Decodable {
        let chars: [String]
        let charStartTimesMs: [Double]
        let charDurationsMs: [Double]

        func seconds() throws -> ElevenLabsAlignment {
            guard chars.count == charStartTimesMs.count, chars.count == charDurationsMs.count else {
                throw URLError(.cannotParseResponse)
            }
            return ElevenLabsAlignment(
                characters: chars,
                characterStartTimesSeconds: charStartTimesMs.map { $0 / 1000 },
                characterEndTimesSeconds: zip(charStartTimesMs, charDurationsMs).map { ($0 + $1) / 1000 }
            )
        }
    }
}
