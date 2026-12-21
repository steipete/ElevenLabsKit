import Foundation

/// HTTP client for ElevenLabs text-to-speech endpoints.
public struct ElevenLabsTTSClient: Sendable {
    /// API key for authentication.
    public var apiKey: String
    /// Timeout for synthesize requests.
    public var requestTimeoutSeconds: TimeInterval
    /// Timeout for list voices requests.
    public var listVoicesTimeoutSeconds: TimeInterval
    /// Base URL for the API (defaults to `https://api.elevenlabs.io`).
    public var baseUrl: URL

    /// Set from listModels() to enforce current limits without an extra request per utterance.
    public var models: [ElevenLabsModel] = []
    /// Called once per HTTP response, including failed attempts.
    public var onResponse: (@Sendable (ElevenLabsResponseMetadata) -> Void)?

    let urlSession: URLSession
    private let sleep: @Sendable (TimeInterval) async -> Void

    public init(
        apiKey: String,
        requestTimeoutSeconds: TimeInterval = 45,
        listVoicesTimeoutSeconds: TimeInterval = 15,
        baseUrl: URL = URL(string: "https://api.elevenlabs.io")!,
        urlSession: URLSession = .shared,
        sleep: (@Sendable (TimeInterval) async -> Void)? = nil
    ) {
        self.apiKey = apiKey
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.listVoicesTimeoutSeconds = listVoicesTimeoutSeconds
        self.baseUrl = baseUrl
        self.urlSession = urlSession
        self.sleep = sleep ?? { seconds in
            guard seconds.isFinite, seconds > 0 else { return }
            let maxWholeSeconds = TimeInterval(UInt64.max / 1_000_000_000)
            let nanoseconds = seconds >= maxWholeSeconds
                ? UInt64.max
                : UInt64(seconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
    }

    /// Synthesizes speech with a hard timeout that cancels any longer request.
    public func synthesizeWithHardTimeout(
        voiceId: String,
        request: ElevenLabsTTSRequest,
        hardTimeoutSeconds: TimeInterval
    ) async throws -> Data {
        guard hardTimeoutSeconds.isFinite, hardTimeoutSeconds > 0 else {
            throw NSError(domain: "ElevenLabsTTS", code: 408, userInfo: [
                NSLocalizedDescriptionKey: "ElevenLabs TTS hard timeout must be greater than zero"
            ])
        }

        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await synthesize(voiceId: voiceId, request: request)
            }
            group.addTask {
                await sleep(hardTimeoutSeconds)
                try Task.checkCancellation()
                throw NSError(domain: "ElevenLabsTTS", code: 408, userInfo: [
                    NSLocalizedDescriptionKey: "ElevenLabs TTS timed out after \(hardTimeoutSeconds)s"
                ])
            }
            guard let data = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            return data
        }
    }

    public func synthesize(voiceId: String, request: ElevenLabsTTSRequest) async throws -> Data {
        try await fetch(synthesisRequest(voiceId, request), audio: true)
    }

    public func synthesizeWithTimestamps(voiceId: String, request: ElevenLabsTTSRequest) async throws -> ElevenLabsTimedAudio {
        let data = try await fetch(synthesisRequest(voiceId, request, timestamps: true), audio: false)
        return try JSONDecoder().decode(ElevenLabsTimedAudio.self, from: data)
    }

    public func streamSynthesize(voiceId: String, request: ElevenLabsTTSRequest) -> AsyncThrowingStream<Data, Error> {
        stream { continuation in
            let bytes = try await openStream(synthesisRequest(voiceId, request, streaming: true), audio: true)
            var buffer = Data()
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count == 2048 {
                    try Task.checkCancellation()
                    continuation.yield(buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty { continuation.yield(buffer) }
        }
    }

    public func streamSynthesizeWithTimestamps(
        voiceId: String, request: ElevenLabsTTSRequest
    ) -> AsyncThrowingStream<ElevenLabsTimedAudio, Error> {
        stream { continuation in
            let req = try synthesisRequest(voiceId, request, streaming: true, timestamps: true)
            let bytes = try await openStream(req, audio: false)
            for try await line in bytes.lines where !line.isEmpty {
                try Task.checkCancellation()
                try continuation.yield(JSONDecoder().decode(ElevenLabsTimedAudio.self, from: Data(line.utf8)))
            }
        }
    }

    func stream<T: Sendable>(
        _ produce: @escaping @Sendable (AsyncThrowingStream<T, Error>.Continuation) async throws -> Void
    ) -> AsyncThrowingStream<T, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await produce(continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func checkedVoiceId(_ voiceId: String) throws -> String {
        guard let id = voiceId.trimmed, !id.contains("/"), id != ".", id != ".." else {
            throw ElevenLabsInvalidRequest("Invalid voice ID.")
        }
        return id
    }

    func httpRequest(_ path: String, query: [URLQueryItem]) -> URLRequest {
        var url = baseUrl.appendingPathComponent(path)
        let items = query.filter { $0.value != nil }
        if !items.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = (components.queryItems ?? []) + items
            // Form-style decoders treat a literal plus in a cursor as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            url = components.url ?? url
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = requestTimeoutSeconds
        req.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        return req
    }

    func synthesisRequest(
        _ voiceId: String, _ request: ElevenLabsTTSRequest, streaming: Bool = false, timestamps: Bool = false
    ) throws -> URLRequest {
        let descriptor = models.first { $0.modelId == (request.model ?? "eleven_multilingual_v2") }
        try request.validate(for: descriptor)
        var path = try "v1/text-to-speech/\(checkedVoiceId(voiceId))"
        if streaming {
            try request.validateStreamingFormat()
            path += "/stream"
        }
        if timestamps { path += "/with-timestamps" }
        let query: [URLQueryItem] = [
            .init(name: "output_format", value: request.format),
            .init(name: "enable_logging", value: request.enableLogging.map(String.init))
        ]
        var req = httpRequest(path, query: query)
        req.httpMethod = "POST"
        req.httpBody = try request.body()
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let accept: String? = switch request.format?.split(separator: "_").first {
        case _ where timestamps: "application/json"
        case "pcm": "audio/pcm"
        case "mp3": "audio/mpeg"
        case nil: streaming ? nil : "audio/mpeg"
        default: nil // Let the service choose the container for other codecs.
        }
        req.setValue(accept, forHTTPHeaderField: "Accept")
        return req
    }

    private func validate(_ response: URLResponse, audio: Bool) throws -> (HTTPURLResponse, Int)? {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        onResponse?(ElevenLabsResponseMetadata(http))
        guard (200..<300).contains(http.statusCode) else { return (http, http.statusCode) }
        let mime = http.mimeType?.lowercased() ?? ""
        if audio, !mime.hasPrefix("audio/"), mime != "application/octet-stream", mime != "application/ogg" {
            return (http, 415)
        }
        return nil
    }

    func fetch(_ request: URLRequest, audio: Bool) async throws -> Data {
        // Preserve the original full-audio retry contract. New synthesis calls avoid ambiguous replays.
        try await retry(replayTransport: request.httpMethod == "GET" || audio) {
            let (data, response) = try await urlSession.data(for: request)
            if let (http, status) = try validate(response, audio: audio) {
                throw ElevenLabsAPIError(http, body: data, status: status)
            }
            return data
        }
    }

    /// Never replay a partially consumed stream.
    private func openStream(_ request: URLRequest, audio: Bool) async throws -> URLSession.AsyncBytes {
        try await retry(replayTransport: false) {
            let (bytes, response) = try await urlSession.bytes(for: request)
            if let (http, status) = try validate(response, audio: audio) {
                var data = Data()
                for try await byte in bytes.prefix(4096) { data.append(byte) }
                throw ElevenLabsAPIError(http, body: data, status: status)
            }
            return bytes
        }
    }

    private func retry<T>(replayTransport: Bool, _ attempt: () async throws -> T) async throws -> T {
        var delays = [0.25, 0.75].makeIterator()
        while true {
            try Task.checkCancellation()
            do {
                return try await attempt()
            } catch {
                guard !Task.isCancelled, let delay = delays.next() else { throw error }
                if let failure = error as? ElevenLabsAPIError,
                   failure.errorCode == 429 || (500...599).contains(failure.errorCode)
                {
                    await sleep(max(delay, failure.metadata.retryAfter ?? 0))
                } else if replayTransport, let transport = error as? URLError,
                          [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                           .dnsLookupFailed, .notConnectedToInternet].contains(transport.code)
                {
                    await sleep(delay)
                } else {
                    throw error
                }
            }
        }
    }
}
