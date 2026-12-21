@_spi(Examples) import ElevenLabsKit
import Foundation
import Testing

struct AudioPayloadKindTests {
    @Test func `untagged MP3 needs consecutive frame headers to override requested PCM`() {
        let frame = Data([0xFF, 0xFB, 0x90, 0]) + Data(repeating: 0, count: 413)
        #expect(AudioPayloadKind.detect(from: frame + Data(repeating: 0, count: 512), requestedOutput: "pcm_44100") == .pcm)
        #expect(AudioPayloadKind.detect(from: frame + frame, requestedOutput: "pcm_44100") == .mp3)
    }

    @Test
    func `requested pcm wins over a frame sync`() {
        let sync = Data([0xFF, 0xFB, 0x10, 0x00])
        #expect(AudioPayloadKind.detect(from: sync, requestedOutput: "pcm_44100") == .pcm)
        #expect(AudioPayloadKind.detect(from: sync, requestedOutput: "mp3_44100_128") == .mp3)
        #expect(AudioPayloadKind.detect(from: Data([0x49, 0x44, 0x33]), requestedOutput: "pcm_44100") == .mp3)
        #expect(AudioPayloadKind.detect(from: Data("RIFF....WAVE".utf8), requestedOutput: "pcm_44100") == .wav)
    }
}
