import Foundation

@_spi(Examples) public enum AudioPayloadKind: Sendable {
    case wav, mp3, pcm, unknown

    public static func detect(from data: Data, requestedOutput: String) -> Self {
        if data.starts(with: "RIFF".utf8), data.dropFirst(8).starts(with: "WAVE".utf8) {
            return .wav
        }
        if data.starts(with: "ID3".utf8) {
            return .mp3
        }
        let pcm = requestedOutput.lowercased().hasPrefix("pcm_")
        if data.first == 0xFF, let second = data.dropFirst().first, second & 0xE0 == 0xE0 {
            // A single PCM sample can resemble frame sync. Require a matching second header.
            if !pcm || hasConsecutiveMP3Frames(data) { return .mp3 }
        }
        return pcm ? .pcm : .unknown
    }

    private static func hasConsecutiveMP3Frames(_ data: Data) -> Bool {
        let header = Array(data.prefix(3))
        guard header.count == 3, header[1] & 6 == 2 else { return false }
        let version = (header[1] >> 3) & 3
        let bitRateIndex = Int(header[2] >> 4)
        let sampleRateIndex = Int((header[2] >> 2) & 3)
        guard version != 1, (1...14).contains(bitRateIndex), sampleRateIndex < 3 else { return false }

        // MPEG Layer III uses 1152 samples per frame in MPEG-1 and 576 in MPEG-2/2.5.
        let rates = version == 3
            ? [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
            : [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        let divisor = version == 3 ? 1 : (version == 2 ? 2 : 4)
        let hz = [44100, 48000, 32000][sampleRateIndex] / divisor
        let padding = Int(header[2] >> 1 & 1)
        let frameSize = (version == 3 ? 144_000 : 72000) * rates[bitRateIndex - 1] / hz + padding
        let next = Array(data.dropFirst(frameSize).prefix(3))
        return next.count == 3 && next[0] == 0xFF && next[1] & 0xFE == header[1] & 0xFE
            && next[2] & 0x0C == header[2] & 0x0C && (1...14).contains(next[2] >> 4)
    }
}
