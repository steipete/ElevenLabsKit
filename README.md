# ElevenLabsKit

[![CI](https://img.shields.io/github/actions/workflow/status/steipete/ElevenLabsKit/ci.yml?branch=main&style=flat-square&label=ci)](https://github.com/steipete/ElevenLabsKit/actions/workflows/ci.yml)
[![GitHub release](https://img.shields.io/github/v/release/steipete/ElevenLabsKit?style=flat-square)](https://github.com/steipete/ElevenLabsKit/releases/latest)
[![Swift 6.3](https://img.shields.io/badge/Swift-6.3-f05138?style=flat-square)](https://www.swift.org)
[![Platforms](https://img.shields.io/badge/platforms-iOS%2017%2B%20%7C%20macOS%2015%2B-blue?style=flat-square)](Package.swift)
[![License](https://img.shields.io/github/license/steipete/ElevenLabsKit?style=flat-square)](LICENSE)

ElevenLabsKit is a Swift 6.3 library for single-voice text to speech on iOS 17+ and macOS 15+. It includes MP3 and PCM players and two macOS examples.

## Start here

Add [the package](https://github.com/steipete/ElevenLabsKit.git) in Xcode under **File → Add Package Dependencies**, select version `0.2.0`, and link the `ElevenLabsKit` product. Never embed a production API key in a distributed app.

This command-line Swift example reads `ELEVENLABS_API_KEY` from the environment, selects an account voice and writes a WAV file.

```swift
import ElevenLabsKit
import Foundation

guard let key = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"], !key.isEmpty else {
    throw CocoaError(.fileReadNoPermission)
}
var client = ElevenLabsTTSClient(apiKey: key)
client.models = try await client.listModels()
let page = try await client.searchVoices()
guard let voiceId = ProcessInfo.processInfo.environment["ELEVENLABS_VOICE_ID"] ?? page.voices.first?.voiceId else {
    throw CocoaError(.fileNoSuchFile)
}
let request = ElevenLabsTTSRequest(text: "Hello", modelId: "eleven_v4", outputFormat: "wav_24000")
let audio = try await client.synthesize(voiceId: voiceId, request: request)
try audio.write(to: URL(fileURLWithPath: "speech.wav"))
```

## Discovery

| Client method | Result |
| --- | --- |
| `listVoices()` | All [v2 voices](https://elevenlabs.io/docs/api-reference/voices/search), following continuation tokens |
| `searchVoices(search:nextPageToken:pageSize:filters:)` | One page. Pass `nextPageToken` while `hasMore` is true. The total can change between calls. |
| `voice(voiceId:)`, `voiceSettings(voiceId:)` | Voice metadata and a separate read of saved settings |
| `sharedVoices(search:page:pageSize:filters:)` | Voice Library page, starting at zero. Discovery does not add voices to your account. |
| `listModels()` | Live capabilities, languages, concurrency groups and request limits. Filter on `canDoTextToSpeech`. |
| `subscription()` | Tier, status, character usage and limit, next reset if available |
| `pronunciationDictionaries(cursor:pageSize:filters:)` | Dictionary IDs and latest versions. Continue with `nextCursor`. |
| `audioEffectsCatalog()` | Available filter, environment and background noise IDs |

Omit optional searches, page tokens and cursors with `nil`. Explicit searches, tokens, cursors and additional filter names and values must be nonblank. Page sizes range from 1 through 100. Supply additional documented filters as `URLQueryItem` values using wire names. Repeat items for lists such as `language` on v2. The client also accepts a custom `baseUrl`, `urlSession`, `requestTimeoutSeconds` (45), `listVoicesTimeoutSeconds` (15 for discovery) and retry `sleep` function.

## Synthesis

`synthesize` returns complete audio. `synthesizeWithHardTimeout` adds a total deadline in seconds. `streamSynthesize` returns an `AsyncThrowingStream<Data, Error>` of HTTP audio chunks. `synthesizeWithTimestamps` and `streamSynthesizeWithTimestamps` return `ElevenLabsTimedAudio` or a stream of those values. Each has decoded `audio` and optional `alignment` and `normalizedAlignment` with characters and start/end times in seconds.

### Models and settings

Model IDs and output formats must be nonblank when supplied. Omit `modelId` for the service default, currently `eleven_multilingual_v2`. The [catalog](https://elevenlabs.io/docs/overview/models) and [changelog](https://elevenlabs.io/docs/changelog) give these limits as of December 21, 2026.

| HTTP model | Characters per request | Settings |
| --- | ---: | --- |
| `eleven_v4`, `eleven_v4_turbo` | 100,000 | Stability, similarity. No speed, style, speaker boost or SSML. |
| `eleven_v3` | 5,000 | Stability 0, 0.5 or 1. No style, speaker boost or request stitching. |
| `eleven_v3_conversational` | 5,000 | Speaker boost, no style |
| `eleven_multilingual_v2` | 10,000 | Style and speaker boost. No language override. |
| `eleven_flash_v2_5` | 40,000 | No style or speaker boost |
| `eleven_flash_v2` | 30,000 | English only, no style or speaker boost |

Use Flash in place of the deprecated `eleven_turbo_v2_5` and `eleven_turbo_v2`. To check current length, language, style and speaker boost support, assign a snapshot to `client.models` as above or call `request.validate(for:)` with the matching model. Refresh the snapshot when capabilities change. Unknown IDs go to the service.

Set the following properties on `ElevenLabsTTSRequest` before sending it. Optional values default to the provider’s settings.

- `stability`, `similarity` and `style` accept 0…1. `speakerBoost` is a Boolean. `speed` accepts 0.7…1.2. `TalkTTSValidation.resolveSpeed(speed:rateWPM:)` treats 175 words per minute as 1×.
- `language` accepts two or three letters. Use a model’s `languages` for valid codes such as `en` or `yue`. `normalize` takes `auto`, `on` or `off`. `seed` is a best-effort `UInt32`.
- `previousText` and `nextText` give context. Up to three `previousRequestIds` and three `nextRequestIds` override text on the same side. Use completed generations from the last two hours. `enableLogging = false` requests enterprise zero retention and disables [stitching](https://elevenlabs.io/docs/eleven-api/guides/how-to/text-to-speech/request-stitching).
- `pronunciationDictionaryLocators` accepts up to three ordered `DictionaryLocator` values. Supply `pronunciationDictionaryId` and optionally `versionId`. Omission selects the latest version.
- `usePvcAsIvc` selects the instant version of a professional clone. `cloneStrength` (0…1) applies to professional clones fine-tuned on the selected v4 model.
- `audioEffects` accepts `AudioEffects` with `filterPresetId`, `environmentId`, `backgroundNoiseId`, `distance` and `sendLevel` (0…1), and `pan` (−1…1). Active reverb and nonzero pan require MP3, WAV or Opus.
- The deprecated `latencyTier` is ignored. Select a low-latency model instead.

### Output and playback

`ElevenLabsTTSClient.outputFormats` lists the [published formats](https://elevenlabs.io/docs/api-reference/text-to-speech/convert). `validatedOutputFormat` checks this list. Requests pass new IDs through to the API.

| Format | Sample rates in Hz | Bitrates in kbps |
| --- | --- | --- |
| `mp3_RATE_BITRATE` | 22050, 24000, 44100 | 32 at 22050, 48 at 24000, 32/64/96/128/192 at 44100 |
| `pcm_RATE`, `wav_RATE` | 8000, 16000, 22050, 24000, 32000, 44100, 48000 | 16-bit samples |
| `opus_48000_BITRATE` | 48000 | 32/64/96/128/192 |
| `ulaw_8000`, `alaw_8000` | 8000 | 64 |

Native WAV is fetch-only. Both HTTP streaming routes accept the 21 other formats in `ElevenLabsTTSClient.streamingOutputFormats`. The default is `mp3_44100_128`. ElevenLabs documents Creator or higher for 192 kbps MP3 and Pro or higher for 44.1 kHz PCM and WAV.

Use `StreamingAudioPlayer.shared.play(stream:)` for MP3 and `PCMStreamingAudioPlayer.shared.play(stream:sampleRate:)` for mono 16-bit PCM. Get the rate from `TalkTTSValidation.pcmSampleRate(from:)`. A new session interrupts the previous session on that player. `stop()` returns the last playback timestamp when available. Check `finished` on the result. The examples buffer WAV for AVAudioPlayer. Use `--no-stream` with an explicit `wav_` format in the CLI. Save Opus and telephony formats without playback.

### Sending partial text over WebSocket

Use `streamInput` when text arrives a phrase at a time. For the [single-voice TTS socket](https://elevenlabs.io/docs/eleven-api/guides/how-to/websockets/realtime-tts), choose Flash or Multilingual v2. Use HTTP for the v3 and v4 families. The socket requires an HTTPS base URL and authenticates the WSS handshake with the same API key header.

Continue the quick start with the following code.

```swift
let input = AsyncThrowingStream<ElevenLabsTextChunk, Error>.makeStream()
let speech = ElevenLabsTTSRequest(text: "", modelId: "eleven_flash_v2_5", outputFormat: "pcm_16000")
var options = ElevenLabsSocketOptions()
options.syncAlignment = true
let chunks = client.streamInput(voiceId: voiceId, request: speech, input: input.stream, options: options)
input.continuation.yield(.init("Hello"))
input.continuation.yield(.init("there.", flush: true))
input.continuation.finish()
for try await chunk in chunks {
    print(chunk.audio.count, chunk.alignment?.characters.count ?? 0)
}
```

Nonempty `request.text` is sent before the input stream. Each chunk ends in a space, added automatically if absent. Send complete words. A space keeps the connection alive. Use `flush` to force a generation or `tryTriggerGeneration` to request one when enough text is buffered. Finish input to signal the end and drain final audio. Chunk alignments use seconds relative to each chunk. Cancellation closes the socket. Interrupted sessions are never replayed.

`ElevenLabsSocketOptions` accepts `autoMode`, `syncAlignment`, `enableSSMLParsing`, `inactivityTimeout` (1…180 seconds) and `chunkLengthSchedule` (50…500 characters per entry). Supply a version for each dictionary. Context, effects and clone overrides require HTTP. Server errors can throw `ElevenLabsSocketError`. Transport and decoding errors propagate.

### Errors and usage

Set `client.onResponse` to receive `ElevenLabsResponseMetadata` per HTTP attempt, including `requestId`, `characterCost`, concurrency counts, rate-limit headers and `retryAfter` when present. For stitching, use a dedicated client copy per concurrent generation and consume the whole stream before reusing its ID.

HTTP failures throw `ElevenLabsAPIError` with `errorCode`, `type`, `code`, `message`, `param`, `requestId` and `metadata`. Local validation throws `ElevenLabsInvalidRequest`. HTTP calls make up to three attempts for 429 and 5xx with backoff and `Retry-After`. Streaming retries stop once a successful response opens. Only discovery and the original full-audio fetch retry transient connection errors. A retry after a lost response may incur another charge.

## Examples

From [the CLI package](Examples/ElevenLabsKitCLI), set `ELEVENLABS_API_KEY` in your environment and run the following commands.

```sh
swift run ElevenLabsKitCLI --help
swift run ElevenLabsKitCLI voices --limit 10
swift run ElevenLabsKitCLI --no-play -o speech.mp3 "Hello"
swift run ElevenLabsKitCLI --no-stream --model-id eleven_v4 --format wav_24000 --no-play --metrics -o speech.wav "Hello"
```

`[speak]` takes positional text or UTF-8 stdin. `voices` and `--voice '?'` list names and IDs. `--search` filters them locally by name or ID. `--limit` accepts nonnegative integers. Omit options to use defaults. Each value must be a separate, nonblank argument. Use `--` before literal speech text that looks like flags. Unset unused voice environment variables. A blank voice selection stops synthesis before any request.

| Flag | Behavior |
| --- | --- |
| `-h`, `--help` | Show usage |
| `--api-key` | Overrides `ELEVENLABS_API_KEY`, `XI_API_KEY` and `ELEVEN_API_KEY` in that order. Prefer the environment to avoid shell history. |
| `-v`, `--voice` | Overrides `ELEVENLABS_VOICE_ID`, `SAG_VOICE_ID`, `XI_VOICE_ID` and finally the first listed voice |
| `--model-id`, `--format` | Model and output IDs |
| `--stream`, `--no-stream` | Stream by default or fetch the whole file |
| `--play`, `--no-play` | Play by default or just download |
| `-o`, `--output` | Save bytes. A `.wav` path defaults to `pcm_44100` with a local WAV header. Native WAV passes through. |
| `--metrics` | Write timing and byte counts to stderr |
| `--latency-tier` | Accepts 0…4 for compatibility, warns and has no effect |

Open [the SwiftUI example](Examples/ElevenLabsKitExample/Package.swift) in Xcode to compare playback and timings. It checks `XI_API_KEY`, `ELEVENLABS_API_KEY`, `ELEVEN_API_KEY` and `ELEVENLABS_XI_API_KEY`, then Keychain and `.netrc`. Voice selection uses `ELEVENLABS_VOICE_ID` then `XI_VOICE_ID`. Leave the legacy latency field blank.

## Tests

```sh
bash scripts/install-linters.sh
export PATH="$PWD/.build/linters:$PATH"
swiftformat Sources Tests Examples --lint
swiftlint lint --strict --config .swiftlint.yml
swift test --enable-code-coverage -Xswiftc -warnings-as-errors
./scripts/check-coverage.sh 70
swift build --package-path Examples/ElevenLabsKitExample
swift build --package-path Examples/ElevenLabsKitCLI
swift test --package-path Examples/ElevenLabsKitCLI
./scripts/check-cli.sh
```

Tests run offline by default. With `ELEVENLABS_API_KEY` set, `ELEVENLABS_LIVE_TESTS=1 swift test --filter LiveTests` uses credits for short clips and checks the public spec, account reads, models, audio effects, stitching, HTTP and WebSocket streams, and alignment. Set `ELEVENLABS_VOICE_ID` to choose the test voice. The suite otherwise prefers a premade voice and falls back to the first listed voice. The key needs read access to voices, models, subscription and pronunciation dictionaries plus synthesis access. The tests never create or modify voices or dictionaries.

[MIT License](LICENSE).
