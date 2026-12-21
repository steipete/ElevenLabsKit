import AVFoundation
@_spi(Examples) import ElevenLabsKit
import SwiftUI

#if os(macOS)
    import AppKit
#endif

@MainActor
@main
struct ElevenLabsKitExampleApp: App {
    enum RequestMode: String, CaseIterable, Identifiable {
        case streaming = "Streaming"
        case fetch = "Fetch"

        var id: String {
            rawValue
        }
    }

    @State private var apiKey: String = ""
    @State private var voiceId: String = ""
    @State private var modelId: String = "eleven_v3"
    @State private var outputFormat: String = "mp3_44100_128"
    @State private var text: String = """
    Hello from ElevenLabsKit. This is a longer streaming test so you can hear audio start while the rest is still generating.
    We’ll keep talking for a few sentences to make latency differences obvious, especially on higher streaming tiers.
    If you can hear this quickly, streaming is working as intended.
    """
    @State private var requestMode: RequestMode = .streaming
    @State private var speedText: String = ""
    @State private var stabilityText: String = ""
    @State private var similarityText: String = ""
    @State private var styleText: String = ""
    @State private var speakerBoost: Bool = true
    @State private var seedText: String = ""
    @State private var normalizeOption: NormalizeOption = .defaultOption
    @State private var languageText: String = ""
    @State private var latencyTierText: String = ""

    @State private var voices: [ElevenLabsVoice] = []
    @State private var isWorking = false
    @State private var status: String = "Ready"
    @State private var audioPlayer: AVAudioPlayer?

    var body: some Scene {
        WindowGroup {
            ContentView(
                apiKey: $apiKey,
                voiceId: $voiceId,
                modelId: $modelId,
                outputFormat: $outputFormat,
                text: $text,
                requestMode: $requestMode,
                speedText: $speedText,
                stabilityText: $stabilityText,
                similarityText: $similarityText,
                styleText: $styleText,
                speakerBoost: $speakerBoost,
                seedText: $seedText,
                normalizeOption: $normalizeOption,
                languageText: $languageText,
                latencyTierText: $latencyTierText,
                voices: $voices,
                isWorking: $isWorking,
                status: $status,
                audioPlayer: $audioPlayer
            )
            .frame(minWidth: 960, minHeight: 920)
        }
    }
}

@MainActor
private struct ContentView: View {
    @Binding var apiKey: String
    @Binding var voiceId: String
    @Binding var modelId: String
    @Binding var outputFormat: String
    @Binding var text: String
    @Binding var requestMode: ElevenLabsKitExampleApp.RequestMode
    @Binding var speedText: String
    @Binding var stabilityText: String
    @Binding var similarityText: String
    @Binding var styleText: String
    @Binding var speakerBoost: Bool
    @Binding var seedText: String
    @Binding var normalizeOption: NormalizeOption
    @Binding var languageText: String
    @Binding var latencyTierText: String

    @Binding var voices: [ElevenLabsVoice]
    @Binding var isWorking: Bool
    @Binding var status: String
    @Binding var audioPlayer: AVAudioPlayer?

    @State private var didBootstrap = false
    @State private var streamTTFBSeconds: Double?
    @State private var streamDownloadSeconds: Double?
    @State private var streamPlaybackSeconds: Double?
    @State private var fetchRequestSeconds: Double?

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 12) {
                GroupBox("Config") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("API Key") {
                            SecureField("xi-api-key", text: $apiKey)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 360)
                        }
                        LabeledContent("Voice ID") {
                            TextField("voice_id", text: $voiceId)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("Model") {
                            TextField("model_id", text: $modelId)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("Output") {
                            TextField("output_format (e.g. pcm_44100 / mp3_44100_128)", text: $outputFormat)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("Request") {
                            Picker("Request", selection: $requestMode) {
                                ForEach(ElevenLabsKitExampleApp.RequestMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(minWidth: 260)
                        }
                    }
                }

                GroupBox("Text") {
                    TextEditor(text: $text)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 140)
                }

                GroupBox("Voice Settings") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("Speed (0.7–1.2)") {
                            TextField("e.g. 1.0", text: $speedText)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("Stability (0–1)") {
                            TextField("e.g. 0.5", text: $stabilityText)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("Similarity (0–1)") {
                            TextField("e.g. 0.8", text: $similarityText)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("Style (0–1)") {
                            TextField("e.g. 0.2", text: $styleText)
                                .textFieldStyle(.roundedBorder)
                        }
                        Toggle("Speaker Boost", isOn: $speakerBoost)
                        LabeledContent("Seed (0…4294967295)") {
                            TextField("optional", text: $seedText)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }

                GroupBox("Request Options") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("Normalize") {
                            Picker("Normalize", selection: $normalizeOption) {
                                ForEach(NormalizeOption.allCases) { option in
                                    Text(option.title).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        LabeledContent("Language") {
                            TextField("e.g. en", text: $languageText)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("Latency Tier (0–4)") {
                            TextField("optional", text: $latencyTierText)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button("List Voices") { Task { await listVoices() } }
                        .disabled(isWorking || apiKey.isEmpty)
                    Button(actionTitle) { Task { await synthesizeAndPlay() } }
                        .disabled(isWorking || apiKey.isEmpty || voiceId.isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Stop") { stopPlayback() }
                        .disabled(isWorking == false && audioPlayer?.isPlaying != true)
                    Spacer()
                    ProgressView()
                        .opacity(isWorking ? 1 : 0)
                }

                Text(status)
                    .foregroundStyle(.secondary)

                GroupBox("Timings") {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Stream TTFB") {
                            Text(formatSeconds(streamTTFBSeconds))
                                .font(.system(.body, design: .monospaced))
                        }
                        LabeledContent("Stream Download") {
                            Text(formatSeconds(streamDownloadSeconds))
                                .font(.system(.body, design: .monospaced))
                        }
                        LabeledContent("Stream Playback") {
                            Text(formatSeconds(streamPlaybackSeconds))
                                .font(.system(.body, design: .monospaced))
                        }
                        LabeledContent("Fetch Request") {
                            Text(formatSeconds(fetchRequestSeconds))
                                .font(.system(.body, design: .monospaced))
                        }
                    }
                }
            }
            .padding()
            .task {
                await bootstrapIfNeeded()
            }

            GroupBox("Voices") {
                List(selection: $voiceId) {
                    ForEach(voices, id: \.voiceId) { voice in
                        voiceRow(voice)
                            .tag(voice.voiceId)
                    }
                }
            }
            .padding()
        }
    }

    private func voiceRow(_ voice: ElevenLabsVoice) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(voice.name ?? "Unnamed")
            Text(voice.voiceId)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private func bootstrapIfNeeded() async {
        guard didBootstrap == false else { return }
        didBootstrap = true

        #if os(macOS)
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        #endif

        if apiKey.isEmpty, let systemKey = ExampleSecrets.discoverElevenLabsAPIKey() {
            apiKey = systemKey
        }
        if voiceId.isEmpty, let systemVoiceId = ExampleSecrets.discoverElevenLabsVoiceID() {
            voiceId = systemVoiceId
        }

        if apiKey.isEmpty == false {
            await listVoices()
        }
    }

    private var actionTitle: String {
        switch requestMode {
        case .streaming:
            "Stream + Play"
        case .fetch:
            "Fetch + Play"
        }
    }

    private func listVoices() async {
        guard isWorking == false else { return }

        isWorking = true
        status = "Listing voices…"
        defer { isWorking = false }

        do {
            let client = ElevenLabsTTSClient(apiKey: apiKey)
            voices = try await client.listVoices()
            status = "Voices: \(voices.count)"

            if voiceId.isEmpty || voices.contains(where: { $0.voiceId == voiceId }) == false {
                voiceId = voices.first?.voiceId ?? voiceId
            }
        } catch {
            handleRequestError(error)
        }
    }

    private func synthesizeAndPlay() async {
        let format = outputFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        guard format.isEmpty || ["pcm_", "wav_", "mp3_"].contains(where: format.hasPrefix) else {
            status = "Playback supports MP3, PCM and WAV."
            return
        }
        guard latencyTierText.isEmpty else {
            status = "Latency tiers are deprecated. Clear the field and select a low-latency model."
            return
        }
        switch requestMode {
        case .streaming:
            await streamAndPlay()
        case .fetch:
            await fetchAndPlay()
        }
    }

    private func makeRequest(outputFormat normalizedOutput: String) -> ElevenLabsTTSRequest {
        let model = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        let isV4 = ["eleven_v4", "eleven_v4_turbo"].contains(model)
        let isFlash = model == "eleven_flash_v2" || model == "eleven_flash_v2_5"
        let supportsStyle = !isV4 && !isFlash && model != "eleven_v3" && model != "eleven_v3_conversational"
        let supportsBoost = !isV4 && !isFlash && model != "eleven_v3"
        return ElevenLabsTTSRequest(
            text: text,
            modelId: modelId,
            outputFormat: normalizedOutput,
            speed: isV4 ? nil : TalkTTSValidation.resolveSpeed(speed: parse(speedText), rateWPM: nil),
            stability: TalkTTSValidation.validatedStability(parse(stabilityText), modelId: modelId),
            similarity: TalkTTSValidation.validatedUnit(parse(similarityText)),
            style: supportsStyle ? TalkTTSValidation.validatedUnit(parse(styleText)) : nil,
            speakerBoost: supportsBoost ? speakerBoost : nil,
            seed: parse(seedText),
            normalize: normalizeOption.requestValue,
            language: languageText.isEmpty || model == "eleven_multilingual_v2" ? nil : languageText
        )
    }

    private func streamAndPlay() async {
        isWorking = true
        status = "Streaming…"
        defer { isWorking = false }
        streamTTFBSeconds = nil
        streamDownloadSeconds = nil
        streamPlaybackSeconds = nil

        let clock = ContinuousClock()
        let start = clock.now

        let normalizedOutput = outputFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = makeRequest(outputFormat: normalizedOutput)

        let client = ElevenLabsTTSClient(apiKey: apiKey)
        let stream = client.streamSynthesize(voiceId: voiceId, request: request)

        do {
            guard let firstChunk = try await stream.first(where: { @Sendable _ in true }) else {
                status = "No audio returned"
                return
            }
            streamTTFBSeconds = seconds(from: clock, since: start)

            let detected = AudioPayloadKind.detect(from: firstChunk, requestedOutput: normalizedOutput)
            let replayStream = AsyncThrowingStream<Data, Error> { continuation in
                let download = Task { @MainActor in
                    defer { streamDownloadSeconds = seconds(from: clock, since: start) }
                    do {
                        continuation.yield(firstChunk)
                        for try await chunk in stream { continuation.yield(chunk) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in download.cancel() }
            }

            switch detected {
            case .wav:
                var data = Data()
                for try await chunk in replayStream { data.append(chunk) }
                guard isWorking else { return }
                audioPlayer = try AVAudioPlayer(data: data)
                status = audioPlayer?.play() == true ? "Playing (WAV)" : "Playback failed"
                return
            case .pcm:
                guard let sampleRate = TalkTTSValidation.pcmSampleRate(from: normalizedOutput) else {
                    status = "Invalid PCM output format"
                    return
                }
                let result = await PCMStreamingAudioPlayer.shared.play(stream: replayStream, sampleRate: sampleRate)
                status = result.finished ? "Finished (PCM)" : "Stopped (PCM) at \(result.interruptedAt ?? 0)s"
            case .mp3, .unknown:
                let result = await StreamingAudioPlayer.shared.play(stream: replayStream)
                status = result.finished ? "Finished (MP3)" : "Stopped (MP3) at \(result.interruptedAt ?? 0)s"
            }
            streamPlaybackSeconds = seconds(from: clock, since: start)
        } catch {
            handleRequestError(error)
        }
    }

    private func fetchAndPlay() async {
        isWorking = true
        status = "Fetching…"
        defer { isWorking = false }
        fetchRequestSeconds = nil

        let clock = ContinuousClock()
        let start = clock.now

        let normalizedOutput = outputFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = makeRequest(outputFormat: normalizedOutput)

        do {
            let client = ElevenLabsTTSClient(apiKey: apiKey)
            let data = try await client.synthesize(voiceId: voiceId, request: request)
            fetchRequestSeconds = seconds(from: clock, since: start)

            let detected = AudioPayloadKind.detect(from: data, requestedOutput: normalizedOutput)

            switch detected {
            case .pcm:
                guard let sampleRate = TalkTTSValidation.pcmSampleRate(from: normalizedOutput) else {
                    status = "Invalid PCM output format"
                    return
                }
                let stream = AsyncThrowingStream<Data, Error> { cont in
                    cont.yield(data)
                    cont.finish()
                }
                let result = await PCMStreamingAudioPlayer.shared.play(stream: stream, sampleRate: sampleRate)
                status = result.finished ? "Finished (PCM)" : "Stopped (PCM) at \(result.interruptedAt ?? 0)s"
            case .wav, .mp3:
                audioPlayer = try AVAudioPlayer(data: data)
                audioPlayer?.play()
                status = detected == .wav ? "Playing (WAV)" : "Playing (MP3)"
            case .unknown:
                let stream = AsyncThrowingStream<Data, Error> { cont in
                    cont.yield(data)
                    cont.finish()
                }
                let result = await StreamingAudioPlayer.shared.play(stream: stream)
                status = result.finished ? "Finished (MP3)" : "Stopped (MP3) at \(result.interruptedAt ?? 0)s"
            }
        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }

    private func stopPlayback() {
        _ = PCMStreamingAudioPlayer.shared.stop()
        _ = StreamingAudioPlayer.shared.stop()
        audioPlayer?.stop()
        audioPlayer = nil
        isWorking = false
        status = "Stopped"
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

    private func handleRequestError(_ error: Error) {
        let message = error.localizedDescription
        if message.contains("output_format_not_allowed"), outputFormat.lowercased().hasPrefix("pcm_") {
            outputFormat = "mp3_44100_128"
            status = "This PCM format is unavailable. Switched to mp3_44100_128."
            return
        }
        status = "Error: \(message)"
    }

    private func parse<Value: LosslessStringConvertible>(_ text: String) -> Value? {
        Value(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

private enum NormalizeOption: String, CaseIterable, Identifiable {
    case defaultOption
    case auto
    case on
    case off

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .defaultOption: "Default"
        case .auto: "Auto"
        case .on: "On"
        case .off: "Off"
        }
    }

    var requestValue: String? {
        self == .defaultOption ? nil : rawValue
    }
}
