import Foundation

public struct ElevenLabsResponseMetadata: Sendable {
    public let statusCode: Int
    public let requestId: String?
    public let characterCost: Double?
    public let currentConcurrentRequests: Int?
    public let maximumConcurrentRequests: Int?
    public let retryAfter: TimeInterval?
    public let rateLimitHeaders: [String: String]

    init(_ response: HTTPURLResponse) {
        func header(_ name: String) -> String? { response.value(forHTTPHeaderField: name) }
        self.statusCode = response.statusCode
        self.requestId = header("request-id")
        self.characterCost = header("character-cost").flatMap(Double.init)
        self.currentConcurrentRequests = header("current-concurrent-requests").flatMap(Int.init)
        self.maximumConcurrentRequests = header("maximum-concurrent-requests").flatMap(Int.init)
        self.retryAfter = header("Retry-After").flatMap(Self.delay)
        var limits: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            guard let name = (key as? String)?.lowercased(), name.contains("ratelimit") || name.contains("rate-limit") else { continue }
            limits[name] = value as? String
        }
        self.rateLimitHeaders = limits
    }

    private static func delay(_ value: String) -> TimeInterval? {
        if let seconds = Double(value), seconds.isFinite, seconds >= 0 { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }
}

public struct ElevenLabsAPIError: CustomNSError, LocalizedError, Sendable {
    public static let errorDomain = "ElevenLabsTTS"
    public let errorCode: Int
    public let metadata: ElevenLabsResponseMetadata
    public let code: String?
    public let type: String?
    public let param: String?
    public let requestId: String?
    public let message: String

    public var errorDescription: String? { "ElevenLabs \(errorCode) \(code ?? type ?? "error"): \(message)" }
    public var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: errorDescription ?? message] }

    init(_ response: HTTPURLResponse, body: Data, status: Int? = nil) {
        let metadata = ElevenLabsResponseMetadata(response)
        self.metadata = metadata
        self.errorCode = status ?? metadata.statusCode
        let bytes = body.prefix(4096)
        let json = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
        let detail = json?["detail"] as? [String: Any] ?? json
        self.code = (detail?["code"] ?? detail?["status"]) as? String
        self.type = detail?["type"] as? String
        self.param = detail?["param"] as? String
        self.requestId = detail?["request_id"] as? String ?? metadata.requestId
        if let errors = json?["detail"] as? [[String: Any]] {
            self.message = errors.map { error in
                let path = (error["loc"] as? [Any] ?? []).map(String.init(describing:)).joined(separator: ".")
                return "\(path): \(error["msg"] as? String ?? "Invalid value")"
            }.joined(separator: ", ")
        } else {
            let fallback = (String(bytes: bytes, encoding: .utf8) ?? "Invalid response").split(whereSeparator: \.isNewline).joined(separator: " ")
            self.message = detail?["message"] as? String ?? json?["detail"] as? String ?? fallback
        }
    }
}

public struct ElevenLabsTimedAudio: Decodable, Sendable {
    public let audio: Data
    public let alignment: ElevenLabsAlignment?
    public let normalizedAlignment: ElevenLabsAlignment?

    enum CodingKeys: String, CodingKey {
        case audio = "audio_base64"
        case alignment
        case normalizedAlignment = "normalized_alignment"
    }
}

public struct ElevenLabsAlignment: Decodable, Sendable {
    public let characters: [String]
    public let characterStartTimesSeconds: [Double]
    public let characterEndTimesSeconds: [Double]

    enum CodingKeys: String, CodingKey {
        case characters
        case characterStartTimesSeconds = "character_start_times_seconds"
        case characterEndTimesSeconds = "character_end_times_seconds"
    }
}
