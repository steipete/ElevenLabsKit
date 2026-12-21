@testable import ElevenLabsKitCLI
import Foundation
import Testing

struct FileSinkTests {
    @Test func `unplayable MP3 data reports a CLI error`() async {
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(Data(repeating: 0, count: 4096))
            continuation.finish()
        }
        await #expect(throws: Error.self) { try await playAudioStream(stream, pcmRate: nil) }
    }

    @Test func `a truncated sample fails export and leaves only complete streamed frames`() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let samples = Data(repeating: 1, count: 15)
        #expect(throws: Error.self) { try FileSink.save(samples, path: url.path, format: "pcm_44100") }
        #expect(!FileManager.default.fileExists(atPath: url.path))

        let sink = try FileSink(path: url.path, format: "pcm_44100")
        try sink.write(samples)
        #expect(throws: Error.self) { try sink.close() }
        let wav = try Data(contentsOf: url)
        #expect(wav.count == 58)
        #expect(wav[40] == 14)
        #expect(wav.dropFirst(44) == samples.dropLast())
    }

    @Test func `fetch and stream preserve containers and wrap raw PCM once`() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".WAV")
        defer { try? FileManager.default.removeItem(at: url) }
        let samples = Data([0xFF, 0xFB, 0, 0])
        try FileSink.save(samples, path: url.path, format: "pcm_44100")
        let wav = try Data(contentsOf: url)
        #expect(wav.count == 48)
        #expect(wav.starts(with: "RIFF".utf8))
        #expect(wav[4] == 40)
        #expect(wav[8..<12] == Data("WAVE".utf8))
        #expect(wav[24..<28] == Data([0x44, 0xAC, 0, 0]))
        #expect(wav[40] == 4)
        #expect(wav.suffix(4) == samples)

        for input in [samples, wav] {
            let sink = try FileSink(path: url.path, format: "pcm_44100")
            try sink.write(input.prefix(2))
            try sink.write(input.dropFirst(2))
            try sink.close()
            #expect(try Data(contentsOf: url) == wav)
        }
        try FileSink.save(wav, path: url.path, format: "pcm_44100")
        #expect(try Data(contentsOf: url) == wav)
        try FileSink.save(samples, path: url.path, format: "mp3_44100_128")
        #expect(try Data(contentsOf: url) == samples)
    }
}
