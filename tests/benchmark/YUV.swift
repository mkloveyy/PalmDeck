import AppKit
import VideoToolbox
import CoreText
let W=3456,H=2234
let rgb=CGColorSpaceCreateDeviceRGB()
func context(_ w:Int,_ h:Int,_ data:UnsafeMutableRawPointer?=nil,_ row:Int=0) -> CGContext {
    CGContext(data:data,width:w,height:h,bitsPerComponent:8,bytesPerRow:row == 0 ? w*4 : row,space:rgb,bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
}
func reference() -> CGImage {
    let c=context(W,H)
    c.setFillColor(CGColor(gray:0.98,alpha:1)); c.fill(CGRect(x:0,y:0,width:W,height:H))
    for r in 0..<42 {
        let line = String(format:"%02d    PalmDeck  远程桌面 · 阅读与编辑    if width > 2560 { return .native }     12 Mbps    60 fps",r)
        let a=NSAttributedString(string:line,attributes:[.font:NSFont.monospacedSystemFont(ofSize:24,weight:.regular),.foregroundColor:NSColor(white:0.12,alpha:1)])
        for x in [32,1760] {
            c.textPosition=CGPoint(x:x,y:H-56-r*52)
            CTLineDraw(CTLineCreateWithAttributedString(a),c)
        }
    }
    return c.makeImage()!
}
let master=reference()
let clock = { ProcessInfo.processInfo.systemUptime }

func make(_ w:Int, _ h:Int) -> CVPixelBuffer {
    var px: CVPixelBuffer?
    precondition(CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,[kCVPixelBufferIOSurfacePropertiesKey:[:]] as CFDictionary,&px) == noErr)
    return px!
}
func source(_ w:Int, _ h:Int) -> CVPixelBuffer {
    let b=make(w,h)
    CVPixelBufferLockBaseAddress(b,[])
    let c=context(w,h)
    c.interpolationQuality = .high
    c.draw(master,in:CGRect(x:0,y:0,width:w,height:h))
    let p=c.data!.assumingMemoryBound(to:UInt8.self)
    let y=CVPixelBufferGetBaseAddressOfPlane(b,0)!.assumingMemoryBound(to:UInt8.self)
    let n=CVPixelBufferGetBytesPerRowOfPlane(b,0)
    for i in 0..<h { for j in 0..<w { y[i*n+j]=UInt8(16+(Int(p[i*c.bytesPerRow+4*j])*219+127)/255) } }
    CVPixelBufferUnlockBaseAddress(b,[])
    return b
}
func slide(_ b: CVPixelBuffer, _ k:Int)->CVPixelBuffer {
    let w=CVPixelBufferGetWidth(b), h=CVPixelBufferGetHeight(b), dst=make(w,h)
    CVPixelBufferLockBaseAddress(b,.readOnly)
    CVPixelBufferLockBaseAddress(dst,[])
    let p=CVPixelBufferGetBaseAddressOfPlane(dst,0)!, s=CVPixelBufferGetBaseAddressOfPlane(b,0)!, n=CVPixelBufferGetBytesPerRowOfPlane(b,0)
    let dy=Int((Double((k*8)%H)*Double(h)/Double(H)).rounded())
    memcpy(p,s+dy*n,(h-dy)*n)
    memcpy(p+(h-dy)*n,s,dy*n)
    memset(CVPixelBufferGetBaseAddressOfPlane(dst,1)!,128,CVPixelBufferGetBytesPerRowOfPlane(dst,1)*h/2)
    CVPixelBufferUnlockBaseAddress(dst,[])
    CVPixelBufferUnlockBaseAddress(b,.readOnly)
    return dst
}
