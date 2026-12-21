@testable import ElevenLabsKit
import Foundation
import Testing

struct ElevenLabsTTSRequestBuildingTests {
    @Test func `empty options only send text`() {
        let payload = ElevenLabsTTSClient.buildPayload(.init(text: "hello", modelId: " ", outputFormat: "pcm_44100", latencyTier: 2))
        #expect(payload as? [String: String] == ["text": "hello"])
    }

    @Test func `voice settings stay nested and preserve false and zero values`() throws {
        let request = ElevenLabsTTSRequest(
            text: "hello", modelId: " eleven_v3 ", speed: 1, stability: 0.5, similarity: 0,
            style: 0.25, speakerBoost: false, seed: .max, normalize: "auto", language: "fr"
        )
        let payload = ElevenLabsTTSClient.buildPayload(request)
        let expected: [String: Any] = [
            "text": "hello", "model_id": "eleven_v3", "seed": UInt32.max,
            "apply_text_normalization": "auto", "language_code": "fr",
            "voice_settings": ["speed": 1, "stability": 0.5, "similarity_boost": 0, "style": 0.25, "use_speaker_boost": false]
        ]
        #expect(try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys) == JSONSerialization.data(withJSONObject: expected, options: .sortedKeys))
    }
}
