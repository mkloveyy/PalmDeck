import Foundation
import VideoToolbox

@main enum CodecTest {
    final class Output {
        var sample: CMSampleBuffer?
        var image: CVImageBuffer?
    }
    static func main() {
        let frame = source(3456,2234)
        for type in [kCMVideoCodecType_H264,kCMVideoCodecType_HEVC] {
            autoreleasepool { check(type, frame) }
        }
    }

    static func check(_ codec: CMVideoCodecType, _ frame: CVPixelBuffer) {
        let name = codec == kCMVideoCodecType_HEVC ? "HEVC" : "H264"
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder:true]
        var session: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator:nil,width:3456,height:2234,codecType:codec,
            encoderSpecification:spec as CFDictionary,imageBufferAttributes:nil,compressedDataAllocator:nil,
            outputCallback:nil,refcon:nil,compressionSessionOut:&session) == 0, let session else {print(name,"unsupported");return}
        defer { VTCompressionSessionInvalidate(session) }
        let options:[CFString:Any] = [
            kVTCompressionPropertyKey_RealTime:true,kVTCompressionPropertyKey_AllowFrameReordering:false,
            kVTCompressionPropertyKey_ExpectedFrameRate:60,kVTCompressionPropertyKey_AverageBitRate:13500000]
        guard VTSessionSetProperties(session,propertyDictionary:options as CFDictionary)==0 else {print(name,"options");return}
        var decoder:VTDecompressionSession?
        defer { if let decoder {VTDecompressionSessionInvalidate(decoder)} }
        var bytes=0, enc=0.0, dec=0.0, count=0, diff=0, total=0
        for i in 0..<72 {
            autoreleasepool {
                let input=slide(frame,i)
                let out=Output()
                let start=clock()
                guard VTCompressionSessionEncodeFrame(session,imageBuffer:input,presentationTimeStamp:CMTime(value:Int64(i),timescale:60),
                    duration:CMTime(value:1,timescale:60),frameProperties:nil,infoFlagsOut:nil,
                    outputHandler:{status,_,sample in if status == 0 {out.sample=sample}})==0,
                    VTCompressionSessionCompleteFrames(session,untilPresentationTimeStamp:.invalid)==0,
                    let sample=out.sample,let format=sample.formatDescription else {return}
                let middle=clock()
                if decoder == nil {
                    let spec = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder:true]
                    guard VTDecompressionSessionCreate(allocator:nil,formatDescription:format,decoderSpecification:spec as CFDictionary,
                        imageBufferAttributes:[kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary,
                        outputCallback:nil,decompressionSessionOut:&decoder)==0 else{return}
                }
                guard let decoder, VTDecompressionSessionDecodeFrame(decoder,sampleBuffer:sample,flags:[],infoFlagsOut:nil,
                    outputHandler:{rc,_,image,_,_ in if rc == 0 {out.image=image}})==0, let image=out.image else {return}
                dec+=clock()-middle
                enc+=middle-start
                count+=1
                bytes+=sample.totalSampleSize
                if i>=5 {
                    CVPixelBufferLockBaseAddress(input,.readOnly)
                    CVPixelBufferLockBaseAddress(image,.readOnly)
                    let p=CVPixelBufferGetBaseAddressOfPlane(input,0)!.assumingMemoryBound(to:UInt8.self)
                    let q=CVPixelBufferGetBaseAddressOfPlane(image,0)!.assumingMemoryBound(to:UInt8.self)
                    let a=CVPixelBufferGetBytesPerRowOfPlane(input,0), b=CVPixelBufferGetBytesPerRowOfPlane(image,0)
                    for y in stride(from:0,to:2234,by:7) {
                        for x in stride(from:0,to:3456,by:5) where p[a*y+x]<210 || q[b*y+x]<210 {
                            diff+=abs(Int(p[a*y+x])-Int(q[b*y+x]))
                            total+=1
                        }
                    }
                    CVPixelBufferUnlockBaseAddress(image,.readOnly)
                    CVPixelBufferUnlockBaseAddress(input,.readOnly)
                }
            }
        }
        print(name,count,"bytes",bytes,"enc",1000*enc/Double(count),"dec",1000*dec/Double(count),"MAE",Double(diff)/Double(total))
    }
}
