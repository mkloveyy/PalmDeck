import AVFAudio
import ScreenCaptureKit

/// 独立于窗口和显示器的系统播放声。仅在用户打开声音后创建流，不注册麦克风输出。
final class SystemSound: NSObject, SCStreamOutput, SCStreamDelegate {
    private let audio = DispatchQueue(label: "PalmDeck.audio", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let slots = DispatchSemaphore(value: 4)
    private var converter: AVAudioConverter? // 仅在音频队列访问
    private var active: SCStream?
    private var generation = 0
    private var onPacket: ((Data) -> Void)?
    private var onError: ((String) -> Void)?

    func start(onPacket: @escaping (Data) -> Void, onError: @escaping (String) -> Void) {
        stop()
        self.onPacket = onPacket
        self.onError = onError
        let session = generation
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                guard let display = content?.displays.first else {
                    self.fail(error?.localizedDescription ?? "找不到可用于系统声音的显示器")
                    return
                }
                let config = SCStreamConfiguration()
                config.width = 2
                config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                config.capturesAudio = true
                config.sampleRate = 48000
                config.channelCount = 2
                config.excludesCurrentProcessAudio = true
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                do {
                    try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.audio)
                    self.active = stream
                    stream.startCapture { [weak self] error in
                        DispatchQueue.main.async {
                            guard let self, self.active === stream else {
                                stream.stopCapture(completionHandler: nil)
                                return
                            }
                            if let error { self.fail(error.localizedDescription) }
                        }
                    }
                } catch {
                    self.fail(error.localizedDescription)
                }
            }
        }
    }

    func stop() {
        generation &+= 1
        let previous = active
        active = nil
        onPacket = nil
        onError = nil
        previous?.stopCapture(completionHandler: nil)
    }

    private func fail(_ reason: String) {
        let report = onError
        stop()
        report?(reason)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active === stream else { return }
            self.fail(error.localizedDescription)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sample.isValid, CMSampleBufferDataIsReady(sample), sample.numSamples > 0,
              slots.wait(timeout: .now()) == .success else { return }
        let chunks = packets(sample)
        DispatchQueue.main.async { [weak self, slots] in
            defer { slots.signal() }
            guard let self, self.active === stream else { return }
            guard let chunks else { self.fail("无法转换 Mac 系统声音"); return }
            for packet in chunks where self.active === stream { self.onPacket?(packet) }
        }
    }

    // AudioBufferList 可能分声道存放。统一转换为 48 kHz 双声道、交错的 16 位小端 PCM。
    func packets(_ sample: CMSampleBuffer) -> [Data]? {
        guard let desc = sample.formatDescription,
              CMFormatDescriptionGetMediaSubType(desc) == kAudioFormatLinearPCM else { return nil }
        let input = AVAudioFormat(cmAudioFormatDescription: desc)
        if converter?.inputFormat != input {
            guard input.sampleRate == 48000, input.channelCount == 2,
                  let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000,
                                             channels: 2, interleaved: true) else { return nil }
            converter = AVAudioConverter(from: input, to: output)
        }
        return try? sample.withAudioBufferList { list, _ -> [Data]? in
            guard let converter,
                  let source = AVAudioPCMBuffer(pcmFormat: input, bufferListNoCopy: list.unsafePointer, deallocator: nil),
                  let count = AVAudioFrameCount(exactly: sample.numSamples), count > 0, count <= source.frameCapacity,
                  let target = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: count) else { return nil }
            source.frameLength = count
            try converter.convert(to: target, from: source)
            let buffer = target.audioBufferList.pointee.mBuffers
            guard let bytes = buffer.mData, Int(buffer.mDataByteSize) == Int(count) * 4 else { return nil }
            let size = Int(buffer.mDataByteSize)
            return stride(from: 0, to: size, by: 16384).map { offset in
                Data(bytes: bytes.advanced(by: offset), count: min(size - offset, 16384))
            }
        }
    }
}
