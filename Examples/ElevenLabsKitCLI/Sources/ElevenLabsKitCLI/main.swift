import AVFoundation
@_spi(Examples) import ElevenLabsKit
import Foundation

@main
struct ElevenLabsKitCLI {
    static func main() async {
        do {
            let parsed = try CLIArguments.parse()
            if parsed.showHelp {
                CLIArguments.printUsage()
                return
            }
            try await run(parsed)
        } catch {
            CLIArguments.printUsage()
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func run(_ args: CLIArguments) async throws {
        let apiKey = args.apiKey ?? CLISecrets.apiKeyFromEnvironment()
        guard let apiKey, apiKey.isEmpty == false else {
            throw CLIError("Missing API key. Set ELEVENLABS_API_KEY or pass --api-key.")
        }

        let client = ElevenLabsTTSClient(apiKey: apiKey)
        switch args.command {
        case .voices:
            let voices = try await client.listVoices()
            let filtered = args.search.map { query in
                voices.filter {
                    ($0.name ?? "").localizedCaseInsensitiveContains(query) || $0.voiceId.localizedCaseInsensitiveContains(query)
                }
            } ?? voices
            let limited = args.limit.map { Array(filtered.prefix($0)) } ?? filtered
            for voice in limited {
                let label = voice.name ?? "Unnamed"
                print("\(label)\t\(voice.voiceId)")
            }
        case .speak:
            let text = try resolveText(from: args)
            let outputFormat = resolveOutputFormat(from: args)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if args.play, let format = outputFormat, !format.isEmpty,
               !["pcm_", "wav_", "mp3_"].contains(where: format.hasPrefix)
            {
                throw CLIError("Playback supports MP3, PCM and WAV. Use --no-play and --output for other formats.")
            }
            let voiceId = try await resolveVoiceId(args: args, client: client)
            let request = ElevenLabsTTSRequest(
                text: text,
                modelId: args.modelId,
                outputFormat: outputFormat
            )

            let options = PlaybackOptions(voiceId: voiceId, play: args.play, outputPath: args.outputPath, metrics: args.metrics)
            if args.stream {
                try await streamAndMaybePlay(client: client, request: request, options: options)
            } else {
                try await fetchAndMaybePlay(client: client, request: request, options: options)
            }
        }
    }
}

private enum CLICommand {
    case speak
    case voices
}

private struct CLIArguments {
    var command: CLICommand = .speak
    var showHelp = false
    var apiKey: String?
    var voiceId: String?
    var modelId: String?
    var outputFormat: String?
    var stream = true
    var play = true
    var metrics = false
    var outputPath: String?
    var search: String?
    var limit: Int?
    var textParts: [String] = []

    static func parse() throws -> CLIArguments {
        var args = CommandLine.arguments.dropFirst()
        var parsed = CLIArguments()
        var warnLatency = false
        if let first = args.first, first == "voices" || first == "speak" {
            parsed.command = first == "voices" ? .voices : .speak
            args.removeFirst()
        }

        while let arg = args.popFirst() {
            switch arg {
            case "--":
                parsed.textParts.append(contentsOf: args)
                args.removeAll()
            case "-h", "--help":
                parsed.showHelp = true
                return parsed
            case "--api-key":
                parsed.apiKey = try requireValue(&args, flag: arg)
            case "-v", "--voice":
                parsed.voiceId = try requireValue(&args, flag: arg)
            case "--model-id":
                parsed.modelId = try requireValue(&args, flag: arg)
            case "--format":
                parsed.outputFormat = try requireValue(&args, flag: arg)
            case "--latency-tier":
                let value = try requireValue(&args, flag: arg)
                guard let tier = Int(value), (0...4).contains(tier) else {
                    throw CLIError("--latency-tier must be an integer from 0 to 4.")
                }
                warnLatency = true
            case "--stream":
                parsed.stream = true
            case "--no-stream":
                parsed.stream = false
            case "--play":
                parsed.play = true
            case "--no-play":
                parsed.play = false
            case "--metrics":
                parsed.metrics = true
            case "-o", "--output":
                parsed.outputPath = try requireValue(&args, flag: arg)
            case "--search":
                parsed.search = try requireValue(&args, flag: arg)
            case "--limit":
                let value = try requireValue(&args, flag: arg)
                guard let limit = Int(value), limit >= 0 else {
                    throw CLIError("--limit must be a non-negative integer.")
                }
                parsed.limit = limit
            default:
                if let separator = arg.firstIndex(of: "=") {
                    let flag = String(arg[..<separator])
                    if valueFlags.contains(flag) {
                        throw CLIError("Pass a separate value for \(flag).")
                    }
                }
                parsed.textParts.append(arg)
            }
        }

        if warnLatency { fputs("warning: --latency-tier is deprecated and ignored.\n", stderr) }
        if parsed.voiceId == "?" {
            parsed.command = .voices
        } else if parsed.command == .speak, parsed.voiceId == nil {
            parsed.voiceId = try CLISecrets.voiceIdFromEnvironment()
        }

        return parsed
    }

    static func printUsage() {
        let text = """
        ElevenLabsKitCLI

        Usage:
          ElevenLabsKitCLI [speak] [options] <text>
          ElevenLabsKitCLI voices [options]

        Options:
          --                     Treat remaining arguments as speech text
          --api-key <key>        API key (default: ELEVENLABS_API_KEY env)
          -v, --voice <id>       Voice ID (or ? to list voices)
          --model-id <id>        Model ID (default: service choice)
          --format <format>      Output format (e.g. pcm_24000, wav_24000, mp3_44100_128)
          --latency-tier <n>     Deprecated, ignored (0-4)
          --stream / --no-stream Stream audio (default: --stream)
          --play / --no-play     Play audio (default: --play)
          --metrics              Print timing + byte metrics to stderr
          -o, --output <path>    Write audio to file

        Voices:
          --search <text>        Filter voices by name/id
          --limit <n>            Limit number of voices (non-negative integer)

        Examples:
          ElevenLabsKitCLI --no-play -o speech.mp3 "Hello"
          ElevenLabsKitCLI voices --limit 10
        """
        print(text)
    }
}

private enum CLISecrets {
    static func apiKeyFromEnvironment() -> String? {
        env("ELEVENLABS_API_KEY")
            ?? env("XI_API_KEY")
            ?? env("ELEVEN_API_KEY")
    }

    static func voiceIdFromEnvironment() throws -> String? {
        for name in ["ELEVENLABS_VOICE_ID", "SAG_VOICE_ID", "XI_VOICE_ID"] where ProcessInfo.processInfo.environment[name] != nil {
            guard let id = env(name) else { throw CLIError("Missing value for \(name).") }
            return id
        }
        return nil
    }

    private static func env(_ name: String) -> String? {
        let value = ProcessInfo.processInfo.environment[name]
        return value?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }
}

private func resolveText(from args: CLIArguments) throws -> String {
    if args.textParts.isEmpty == false {
        return args.textParts.joined(separator: " ")
    }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard data.isEmpty == false, let text = String(data: data, encoding: .utf8) else {
        throw CLIError("Missing input text.")
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.isEmpty == false else { throw CLIError("Missing input text.") }
    return trimmed
}

private func resolveVoiceId(args: CLIArguments, client: ElevenLabsTTSClient) async throws -> String {
    if let voiceId = args.voiceId {
        return voiceId
    }
    let voices = try await client.listVoices()
    guard let first = voices.first else { throw CLIError("No voices available.") }
    return first.voiceId
}

private func resolveOutputFormat(from args: CLIArguments) -> String? {
    if let outputFormat = args.outputFormat {
        return outputFormat
    }
    guard let outputPath = args.outputPath else { return nil }
    let lower = outputPath.lowercased()
    if lower.hasSuffix(".wav") {
        return "pcm_44100"
    }
    if lower.hasSuffix(".mp3") {
        return "mp3_44100_128"
    }
    return nil
}

private func seconds(from clock: ContinuousClock, since start: ContinuousClock.Instant) -> Double {
    let duration = clock.now - start
    let components = duration.components
    return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
}

private func formatSeconds(_ value: Double?) -> String {
    guard let value else { return "—" }
    return String(format: "%.2fs", value)
}

private struct PlaybackOptions {
    let voiceId: String
    let play: Bool
    let outputPath: String?
    let metrics: Bool
}

private func fetchAndMaybePlay(
    client: ElevenLabsTTSClient,
    request: ElevenLabsTTSRequest,
    options: PlaybackOptions
) async throws {
    let clock = ContinuousClock()
    let start = clock.now

    let data = try await client.synthesize(voiceId: options.voiceId, request: request)
    let requestSeconds = seconds(from: clock, since: start)
    if let outputPath = options.outputPath {
        try FileSink.save(data, path: outputPath, format: request.outputFormat)
    }
    if options.metrics {
        let bytes = data.count
        let message = String(format: "fetch_request_seconds=%.2f bytes=%d", requestSeconds, bytes)
        fputs("\(message)\n", stderr)
    }
    guard options.play else { return }

    let normalizedOutput = request.outputFormat?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let detected = AudioPayloadKind.detect(from: data, requestedOutput: normalizedOutput)

    switch detected {
    case .pcm, .unknown:
        let rate = TalkTTSValidation.pcmSampleRate(from: normalizedOutput)
        if detected == .pcm, rate == nil { throw CLIError("Invalid PCM output format.") }
        let stream = AsyncThrowingStream<Data, Error> { cont in
            cont.yield(data)
            cont.finish()
        }
        try await playAudioStream(stream, pcmRate: rate)
    case .wav, .mp3:
        try await playWithAVAudioPlayer(data)
    }
}

private func streamAndMaybePlay(
    client: ElevenLabsTTSClient,
    request: ElevenLabsTTSRequest,
    options: PlaybackOptions
) async throws {
    let clock = ContinuousClock()
    let start = clock.now
    let stream = client.streamSynthesize(voiceId: options.voiceId, request: request)
    let format = request.outputFormat?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    // All iterators of an AsyncThrowingStream consume the same queue.
    let first = try await stream.first { _ in true }
    let ttfb = first.map { _ in seconds(from: clock, since: start) }
    let kind = first.map { AudioPayloadKind.detect(from: $0, requestedOutput: format) }
    let isPCM = kind == .pcm
    let rate = isPCM ? TalkTTSValidation.pcmSampleRate(from: format) : nil
    if options.play {
        guard first != nil else { throw CLIError("No audio returned.") }
        if isPCM, rate == nil { throw CLIError("Invalid PCM output format.") }
    }

    let audio = AsyncThrowingStream<Data, Error>.makeStream()
    let downloadTask = Task {
        do {
            let sink = try options.outputPath.map { try FileSink(path: $0, format: format) }
            var bytes = 0
            func consume(_ chunk: Data) throws {
                try sink?.write(chunk)
                if options.play { audio.continuation.yield(chunk) }
                bytes += chunk.count
            }
            do {
                if let first { try consume(first) }
                for try await chunk in stream { try consume(chunk) }
            } catch {
                try sink?.close()
                throw error
            }
            try sink?.close()
            audio.continuation.finish()
            return (bytes, seconds(from: clock, since: start))
        } catch {
            audio.continuation.finish(throwing: error)
            throw error
        }
    }

    if options.play {
        do {
            if kind == .wav {
                let data = try await audio.stream.reduce(into: Data()) { $0.append($1) }
                try await playWithAVAudioPlayer(data)
            } else {
                try await playAudioStream(audio.stream, pcmRate: rate)
            }
        } catch {
            if options.outputPath == nil { downloadTask.cancel() }
            _ = try await downloadTask.value
            throw error
        }
    }
    let (bytes, download) = try await downloadTask.value
    if options.metrics {
        let played = options.play ? seconds(from: clock, since: start) : nil
        let message = "stream_ttfb=\(formatSeconds(ttfb)) stream_download=\(formatSeconds(download)) stream_playback=\(formatSeconds(played)) bytes=\(bytes)"
        fputs("\(message)\n", stderr)
    }
}

func playAudioStream(_ stream: AsyncThrowingStream<Data, Error>, pcmRate: Double?) async throws {
    let result: StreamingPlaybackResult = if let pcmRate {
        await PCMStreamingAudioPlayer.shared.play(stream: stream, sampleRate: pcmRate)
    } else {
        await StreamingAudioPlayer.shared.play(stream: stream)
    }
    guard result.finished else { throw CLIError("Audio playback failed.") }
}

private func playWithAVAudioPlayer(_ data: Data) async throws {
    let player = try AVAudioPlayer(data: data)
    guard player.play() else { throw CLIError("Audio playback failed.") }
    while player.isPlaying {
        try await Task.sleep(nanoseconds: 100_000_000)
    }
}

final class FileSink {
    private static let incompleteSample = CLIError("PCM data ends with an incomplete 16-bit sample.")
    private let handle: FileHandle
    private var sampleRate: UInt32?
    private var prefix = Data()
    private var pcmBytes: Int?

    private static func wavRate(path: String, format: String?) throws -> UInt32? {
        guard path.lowercased().hasSuffix(".wav"), let rate = TalkTTSValidation.pcmSampleRate(from: format) else { return nil }
        guard let value = UInt32(exactly: rate), value <= UInt32.max / 2 else { throw CLIError("Invalid PCM output format.") }
        return value
    }

    private static func header(rate: UInt32, size: Int) throws -> Data {
        guard size.isMultiple(of: 2) else { throw incompleteSample }
        guard size <= Int(UInt32.max) - 36 else { throw CLIError("Audio exceeds the WAV size limit.") }
        var data = Data("RIFF".utf8)
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(size + 36))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(16)
        data.append(contentsOf: [1, 0, 1, 0]) // PCM, mono
        append(rate)
        append(rate * 2)
        data.append(contentsOf: [2, 0, 16, 0]) // Two bytes per frame, 16 bits per sample
        data.append(contentsOf: "data".utf8)
        append(UInt32(size))
        return data
    }

    static func save(_ data: Data, path: String, format: String?) throws {
        let url = URL(fileURLWithPath: path)
        if let rate = try wavRate(path: path, format: format),
           AudioPayloadKind.detect(from: data, requestedOutput: "pcm_") == .pcm
        {
            try (header(rate: rate, size: data.count) + data).write(to: url, options: .atomic)
        } else {
            try data.write(to: url, options: .atomic)
        }
    }

    init(path: String, format: String?) throws {
        self.sampleRate = try Self.wavRate(path: path, format: format)
        let url = URL(fileURLWithPath: path)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        self.handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
    }

    func write(_ data: Data) throws {
        if sampleRate != nil, pcmBytes == nil {
            prefix.append(data)
            if prefix.count >= 12 { try writePrefix() }
        } else {
            try handle.write(contentsOf: data)
            pcmBytes? += data.count
        }
    }

    private func writePrefix() throws {
        guard let sampleRate else { return }
        if AudioPayloadKind.detect(from: prefix, requestedOutput: "pcm_") == .pcm {
            try handle.write(contentsOf: Self.header(rate: sampleRate, size: 0))
            pcmBytes = prefix.count
        } else {
            self.sampleRate = nil
        }
        try handle.write(contentsOf: prefix)
        prefix.removeAll()
    }

    func close() throws {
        if pcmBytes == nil { try writePrefix() }
        if let sampleRate, let pcmBytes {
            let completeBytes = pcmBytes - pcmBytes % 2
            let header = try Self.header(rate: sampleRate, size: completeBytes)
            if completeBytes != pcmBytes {
                try handle.truncate(atOffset: UInt64(header.count + completeBytes))
            }
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: header)
        }
        try handle.close()
        if let pcmBytes, !pcmBytes.isMultiple(of: 2) { throw Self.incompleteSample }
    }
}

private struct CLIError: LocalizedError {
    let message: String
    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        message
    }
}

private let valueFlags: Set<String> = [
    "--voice", "-v", "--search", "--limit", "--api-key", "--output", "-o", "--model-id", "--format", "--latency-tier"
]

private func requireValue(_ args: inout ArraySlice<String>, flag: String) throws -> String {
    guard let value = args.popFirst(),
          !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !valueFlags.contains(String(value.prefix { $0 != "=" })),
          !["--", "--metrics", "--stream", "--no-stream", "--play", "--no-play", "--help", "-h"].contains(value)
    else {
        throw CLIError("Missing value for \(flag).")
    }
    return value
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
