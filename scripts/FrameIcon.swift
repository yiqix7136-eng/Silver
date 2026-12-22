import Foundation
import CoreGraphics
import ImageIO

// Keep the square master intact. Apply macOS icon metrics once before downsampling.
let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, nil)!
let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
let canvas = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
canvas.clear(CGRect(x: 0, y: 0, width: 1024, height: 1024))
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let path = CGMutablePath()
path.move(to: CGPoint(x: 512, y: 100))
for i in 0..<4 {
    let turn = CGAffineTransform(translationX: 512, y: 512)
        .rotated(by: CGFloat(i) * .pi / 2).translatedBy(x: -512, y: -512)
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(turn) }
    path.addLine(to: p(699,100))
    path.addCurve(to:p(874,150), control1:p(809,100), control2:p(844,120))
    path.addCurve(to:p(924,325), control1:p(904,180), control2:p(924,215))
    path.addLine(to:p(924,512))
}
path.closeSubpath()
canvas.saveGState()
canvas.setShadow(offset: CGSize(width: 0, height: -10), blur: 20,
                 color: CGColor(gray: 0, alpha: 0.23))
canvas.addPath(path)
canvas.setFillColor(gray: 0.1, alpha: 1)
canvas.fillPath()
canvas.restoreGState()
canvas.addPath(path)
canvas.clip()
canvas.interpolationQuality = .high
canvas.draw(image, in: tile)
let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[2]) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(out, canvas.makeImage()!, nil)
precondition(CGImageDestinationFinalize(out))
