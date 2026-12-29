import AVFAudio

final class ViewerSound {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private var queued = 0

    init() throws {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.format)
        try engine.start()
        player.play()
    }

    static func buffer(_ pcm: Data) -> AVAudioPCMBuffer? {
        guard (4...16384).contains(pcm.count), pcm.count % 4 == 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(pcm.count / 4)),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = buffer.frameCapacity
        pcm.withUnsafeBytes { bytes in
            for i in 0..<(bytes.count / 2) {
                let raw = bytes.loadUnaligned(fromByteOffset: i*2, as: Int16.self)
                channels[i%2][i/2] = Float(Int16(littleEndian: raw)) / 32768
            }
        }
        return buffer
    }

    func play(_ pcm: Data) {
        guard queued < 8, let buffer = Self.buffer(pcm) else { return }
        queued += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { self?.queued -= 1 }
        }
    }
    deinit { player.stop(); engine.stop() }
}
