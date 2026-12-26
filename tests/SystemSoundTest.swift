import AVFAudio
import CoreMedia

// 只用合成采样检查分包与声道顺序，不调用 start()，不申请 Mac 录屏或录音权限。
@main
struct SystemSoundTest {
    static func sample(_ n: Int, interleaved: Bool, rate: Double = 48000, channels: UInt32 = 2) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: interleaved)!
        let src = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(n))!
        src.frameLength = UInt32(n)
        for i in 0..<n {
            src.floatChannelData![0][i * src.stride] = i % 2 == 0 ? 0.5 : 0.75
            if channels > 1 { src.floatChannelData![1][i * src.stride] = -0.25 }
        }
        let time = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(rate)),
                                      presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        let buffer = try CMSampleBuffer(dataBuffer: nil, formatDescription: format.formatDescription, numSamples: n,
                                        sampleTimings: [time], sampleSizes: [Int(format.streamDescription.pointee.mBytesPerFrame)])
        try buffer.setDataBuffer(fromAudioBufferList: src.audioBufferList)
        return buffer
    }

    static func main() throws {
        let sound = SystemSound()
        for interleaved in [false, true] {
            for frames in [1, 480, 960, 4096, 4097, 8192, 9200] {
                let packets = sound.packets(try sample(frames, interleaved: interleaved))!
                precondition(packets.count == (frames + 4095) / 4096)
                precondition(packets.reduce(0) { $0 + $1.count } == frames * 4)
                for packet in packets {
                    precondition((4...16384).contains(packet.count) && packet.count % 4 == 0)
                    for i in stride(from: 0, to: packet.count, by: 4) {
                        let left = Int16(bitPattern: UInt16(packet[i]) + UInt16(packet[i+1]) * 256)
                        let right = Int16(bitPattern: UInt16(packet[i+2]) + UInt16(packet[i+3]) * 256)
                        precondition(abs(Int(left) - (i % 8 == 0 ? 16384 : 24576)) <= 1 && abs(Int(right) + 8192) <= 1)
                    }
                }
            }
        }
        let wrongRate = try sample(480, interleaved: false, rate: 44100)
        let mono = try sample(480, interleaved: false, channels: 1)
        precondition(sound.packets(wrongRate) == nil && sound.packets(mono) == nil)
        sound.stop()
        print("系统声音双声道转换、16 位小端格式、分包和异常格式测试通过")
    }
}
