# Changelog

## Unreleased

## 0.2.1 — 2026-12-22

**Highlights:** A blank voice override now stops synthesis before the CLI can send your text to ElevenLabs with the wrong voice (#21).

- Reject blank discovery filters, model and format selections, CLI option values and voice overrides before contacting ElevenLabs. Missing values no longer consume the next flag or select a fallback voice.

## 0.2.0 — 2026-12-21

**Highlights:** Stream text to ElevenLabs over WebSocket as it arrives, generate timestamped speech over HTTP, and search voices with the v2 API (#18, #19).

- Send partial text over a single-voice WebSocket and consume audio and character timings while more text arrives.
- Discover models and their current limits, page and search v2 voices, inspect shared voices, settings, dictionaries, effects and subscription usage.
- Support timestamped speech, stitching, pronunciation dictionaries, v4 clone strength, audio effects, three-letter languages and all 28 published output formats.
- Expose request IDs, character costs, concurrency and structured API errors. Honor Retry-After on HTTP calls without replaying opened streams.
- Stop sending deprecated latency optimization. Keep the Swift option and CLI flag for compatibility, correct CLI model help and report fetch metrics with playback disabled.
- Keep MP3 packets in order when all queue buffers are busy and finish failed playback when Audio Queue cannot return a buffer. The CLI reports failed playback (#9, #13). Thanks @SebTardif.
- Schedule PCM before starting playback and wait for every buffer to play through the output device (#10). Thanks @SebTardif.
- Respect requested PCM when a sample resembles an MP3 frame and write a WAV container for fetched or streamed PCM saved to a .wav file. Play WAV responses at their declared sample rate (#11, #12). Thanks @SebTardif.
- Pin CI and local lint tooling to checksum-verified SwiftFormat 0.64.8 and SwiftLint 0.65.1 so upstream rule changes cannot break unchanged code.
- Run CI and release verification on Xcode 27, preserving Swift 6.3 and macOS 15 minimums and honoring the selected Xcode in the local release helper.

## 0.1.3 — 2026-09-13

**Highlights:** Fix the double-close crash when stopping MP3 playback.

- Fix overlapping MP3 stop and stream completion closing the same parser twice; serialize teardown with parsing and keep callback context alive until native resources are disposed.
- Reject invalid CLI voice limits and streaming latency tiers before requests, preventing negative voice limits from crashing after a successful voice listing.

## 0.1.2 — 2026-08-02

- Fix non-streaming output-format selection, provider speed validation, retry cancellation, and replacement of active playback sessions.
- Refresh the package, examples, formatting, and CI baseline for Swift 6.3.

## 0.1.1 — 2026-04-28

- Refresh package metadata for the patch release after dependency verification.

## 0.1.0 — 2026-01-19

- ElevenLabs TTS client with retry/backoff, timeouts, and voice listing.
- Async/await streaming + fetch synthesize APIs with output-format handling (mp3/pcm).
- Streaming playback engines: MP3 (AudioQueue) + PCM (AVAudioEngine/AVAudioPlayerNode).
- AudioToolbox client wrapper for testable MP3 playback and queue lifecycle.
- Request helpers for model-specific validation (speed, stability, seed, latency, normalize, language).
- SwiftUI example app: API key/voice bootstrapping, voices list, streaming vs fetch, playback controls, timings, advanced voice parameters.
- CLI example: sag-style interface with streaming/fetch playback, file output, and metrics.
- Streaming playback teardown guard + regression coverage for buffer waiters.
