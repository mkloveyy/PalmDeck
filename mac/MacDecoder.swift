import VideoToolbox
import CoreImage
import ImageIO
import QuartzCore

// H.264 / HEVC 保留解码器的像素缓冲区，只有 JPEG 或旧显示路径才使用 CGImage。
final class ViewerFrame {
    let pixels: CVPixelBuffer?
    let bitmap: CGImage?
    let width: Int, height: Int
    let decodedAt = CACurrentMediaTime()

    init(_ pixels: CVPixelBuffer) {
        self.pixels = pixels
        bitmap = nil
        width = CVPixelBufferGetWidth(pixels)
        height = CVPixelBufferGetHeight(pixels)
    }
    init(_ bitmap: CGImage) {
        self.bitmap = bitmap
        pixels = nil
        width = bitmap.width
        height = bitmap.height
    }
}

// One serial decoder per connection. No frame or desktop data is persisted.
final class MacDecoder {
    static let canDecodeHEVC = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameters: [Data] = []
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private(set) var hardware = false

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    static func jpeg(_ data: Data, limit: Int = 2560) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String:Any],
              let w = meta[kCGImagePropertyPixelWidth as String] as? Int,
              let h = meta[kCGImagePropertyPixelHeight as String] as? Int,
              MacStream.validSize(w, h, limit: limit) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private func start(_ vps: Data?, _ sps: Data, _ pps: Data, width: Int, height: Int) -> Bool {
        let sets = [vps,sps,pps].compactMap { $0 }
        if session != nil && parameters == sets { return true }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        let status = sps.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
            pps.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                if let vps {
                    return vps.withUnsafeBytes { (v: UnsafeRawBufferPointer) in
                        CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3,
                            parameterSetPointers: [v.bindMemory(to: UInt8.self).baseAddress!,
                                a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!],
                            parameterSetSizes: [v.count,a.count,b.count], nalUnitHeaderLength: 4,
                            extensions: nil, formatDescriptionOut: &format)
                    }
                }
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                    parameterSetPointers: [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!],
                    parameterSetSizes: [a.count,b.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard status == noErr, let format, format.dimensions.width == width, format.dimensions.height == height else { return false }
        let spec = [vps == nil ? kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder :
                    kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
            decoderSpecification: spec, imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session) == noErr,
            let session else { return false }
        parameters = sets
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        var used: CFTypeRef?
        _ = withUnsafeMutablePointer(to: &used) {
            VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                  allocator: nil, valueOut: $0)
        }
        hardware = used as? Bool == true
        return true
    }

    private final class Frame { var buffer: CVPixelBuffer? }

    func decode(_ data: Data, width: Int, height: Int, limit: Int = 2560) -> CGImage? {
        guard let pixels = decodePixels(data, width: width, height: height, limit: limit) else { return nil }
        let image = CIImage(cvPixelBuffer: pixels)
        return context.createCGImage(image, from: image.extent)
    }

    func decodePixels(_ data: Data, width: Int, height: Int, limit: Int, hevc: Bool = false) -> CVPixelBuffer? {
        guard min(width,height) >= 2, MacStream.validSize(width, height, limit: limit),
              data.count <= 6 * 1024 * 1024 else { return nil }
        let prefix = Data([0,0,0,1])
        var vps: Data?, sps: Data?, pps: Data?, packet = Data()
        guard data.starts(with: prefix) else { return nil }
        var i = data.startIndex + 4
        var count = 0
        while i < data.endIndex {
            let end = data.range(of: prefix, in: i..<data.endIndex)?.lowerBound ?? data.endIndex
            count += 1
            guard end > i, count <= 256 else { return nil }
            let nal = data[i..<end]
            guard !hevc || nal.count >= 2 else { return nil }
            switch (hevc, hevc ? (data[i] >> 1) & 63 : data[i] & 31) {
            case (true,32): vps = Data(nal)
            case (true,33), (false,7): sps = Data(nal)
            case (true,34), (false,8): pps = Data(nal)
            default:
                var n = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &n) { packet.append(contentsOf: $0) }
                packet.append(nal)
            }
            i = end + 4
        }
        if vps != nil || sps != nil || pps != nil {
            guard !hevc || vps != nil, let sps, let pps, start(vps, sps, pps, width: width, height: height) else { return nil }
        }
        guard let session, let format, format.dimensions.width == width, format.dimensions.height == height,
              CMFormatDescriptionGetMediaSubType(format) == (hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264), !packet.isEmpty else { return nil }
        var block: CMBlockBuffer?, sample: CMSampleBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: packet.count,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: packet.count, flags: 0,
            blockBufferOut: &block) == noErr, let block,
            packet.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                offsetIntoDestination: 0, dataLength: $0.count) }) == noErr,
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                sampleSizeEntryCount: 1, sampleSizeArray: [packet.count], sampleBufferOut: &sample) == noErr,
            let sample else { return nil }
        let result = Frame()
        let rc = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, image, _, _ in
            if status == noErr { result.buffer = image }
        }
        return rc == noErr ? result.buffer : nil
    }
}
