import AVFoundation
@testable import ElevenLabsKit
import Testing

struct PlaybackAdapterTests {
    @Test @MainActor func `stopped AVAudioPlayerNode has no playback time`() throws {
        let engine = AVAudioEngine()
        let adapter = AVAudioPlayerNodeAdapter()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))

        adapter.attach(to: engine)
        adapter.connect(to: engine, format: format)
        adapter.stop()

        #expect(adapter.isPlaying == false)
        #expect(adapter.currentTimeSeconds() == nil)
    }

    @Test @MainActor func `streaming audio player stop without playback returns nil`() {
        #expect(StreamingAudioPlayer.shared.stop() == nil)
    }
}
