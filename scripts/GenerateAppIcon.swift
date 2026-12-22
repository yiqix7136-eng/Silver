import AppKit
import CoreGraphics
import Foundation

let output = CommandLine.arguments.dropFirst().first ?? "work/AppIcon.iconset"
let fileManager = FileManager.default
try fileManager.createDirectory(atPath: output, withIntermediateDirectories: true)

let canvas = 1024
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: canvas,
    pixelsHigh: canvas,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
graphics.imageInterpolation = .high
let context = graphics.cgContext

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: red, green: green, blue: blue, alpha: alpha)
}

func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fillGradient(_ path: CGPath, _ colors: [CGColor], start: CGPoint, end: CGPoint) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end, options: [])
    context.restoreGState()
}

func strokeCircle(_ rect: CGRect, color stroke: CGColor, width: CGFloat) {
    context.setStrokeColor(stroke)
    context.setLineWidth(width)
    context.strokeEllipse(in: rect)
}

// Softly lit, midnight-colored app tile.
let background = roundedPath(CGRect(x: 17, y: 17, width: 990, height: 990), radius: 220)
fillGradient(background, [color(0.15, 0.20, 0.31), color(0.055, 0.075, 0.13)], start: CGPoint(x: 170, y: 950), end: CGPoint(x: 875, y: 80))
context.saveGState()
context.addPath(background)
context.clip()
let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color(0.96, 0.37, 0.27, 0.25), color(0.96, 0.37, 0.27, 0)] as CFArray, locations: [0, 1])!
context.drawRadialGradient(glow, startCenter: CGPoint(x: 720, y: 730), startRadius: 10, endCenter: CGPoint(x: 720, y: 730), endRadius: 510, options: [])
context.restoreGState()

// A grooved vinyl record peeking out from behind the sleeve.
let discRect = CGRect(x: 404, y: 222, width: 510, height: 510)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -23), blur: 44, color: color(0, 0, 0, 0.48))
context.addEllipse(in: discRect)
context.clip()
let discGradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color(0.34, 0.39, 0.49), color(0.08, 0.10, 0.16), color(0.22, 0.26, 0.34)] as CFArray, locations: [0, 0.52, 1])!
context.drawLinearGradient(discGradient, start: CGPoint(x: 415, y: 740), end: CGPoint(x: 914, y: 205), options: [])
context.restoreGState()
for radius in stride(from: CGFloat(224), through: CGFloat(133), by: -13) {
    let rect = CGRect(x: discRect.midX - radius, y: discRect.midY - radius, width: radius * 2, height: radius * 2)
    strokeCircle(rect, color: color(0.78, 0.82, 0.9, 0.105), width: 2)
}
let label = CGRect(x: discRect.midX - 86, y: discRect.midY - 86, width: 172, height: 172)
fillGradient(CGPath(ellipseIn: label, transform: nil), [color(0.99, 0.48, 0.31), color(0.74, 0.20, 0.33)], start: CGPoint(x: label.minX, y: label.maxY), end: CGPoint(x: label.maxX, y: label.minY))
context.setFillColor(color(0.08, 0.1, 0.15))
context.fillEllipse(in: CGRect(x: discRect.midX - 11, y: discRect.midY - 11, width: 22, height: 22))

// Album sleeve with a small geometric sunset and sound-wave motif.
context.saveGState()
context.translateBy(x: 472, y: 512)
context.rotate(by: -0.105)
let sleeve = CGRect(x: -306, y: -344, width: 590, height: 688)
let sleevePath = roundedPath(sleeve, radius: 30)
context.setShadow(offset: CGSize(width: 0, height: -24), blur: 48, color: color(0, 0, 0, 0.52))
context.addPath(sleevePath)
context.setFillColor(color(0.96, 0.94, 0.87))
context.fillPath()
context.restoreGState()

context.saveGState()
context.translateBy(x: 472, y: 512)
context.rotate(by: -0.105)
let artwork = CGRect(x: -284, y: -322, width: 546, height: 644)
let artPath = roundedPath(artwork, radius: 22)
fillGradient(artPath, [color(0.99, 0.68, 0.40), color(0.94, 0.38, 0.32), color(0.20, 0.42, 0.52)], start: CGPoint(x: artwork.minX, y: artwork.maxY), end: CGPoint(x: artwork.maxX, y: artwork.minY))

context.saveGState()
context.addPath(artPath)
context.clip()
context.setFillColor(color(1, 0.79, 0.46, 0.9))
context.fillEllipse(in: CGRect(x: -155, y: 82, width: 310, height: 310))
context.setFillColor(color(0.11, 0.20, 0.29, 0.92))
let hills = CGMutablePath()
hills.move(to: CGPoint(x: -300, y: -30))
hills.addCurve(to: CGPoint(x: 280, y: -67), control1: CGPoint(x: -143, y: 92), control2: CGPoint(x: 66, y: -121))
hills.addLine(to: CGPoint(x: 300, y: -360))
hills.addLine(to: CGPoint(x: -300, y: -360))
hills.closeSubpath()
context.addPath(hills)
context.fillPath()

// Three fine grooves echo the circular vinyl beneath the sleeve.
for y in stride(from: CGFloat(-217), through: CGFloat(-178), by: 15) {
    context.setStrokeColor(color(0.92, 0.85, 0.71, 0.62))
    context.setLineWidth(2)
    context.move(to: CGPoint(x: -196, y: y))
    context.addCurve(to: CGPoint(x: 190, y: y + 2), control1: CGPoint(x: -50, y: y + 16), control2: CGPoint(x: 62, y: y - 14))
    context.strokePath()
}

// A simple four-bar waveform mark on the cover.
context.setLineCap(.round)
context.setStrokeColor(color(1, 0.92, 0.77, 0.95))
context.setLineWidth(11)
let bars: [(CGFloat, CGFloat)] = [(-74, 30), (-26, 57), (22, 39), (70, 68)]
for (x, height) in bars {
    context.move(to: CGPoint(x: x, y: -48 - height / 2))
    context.addLine(to: CGPoint(x: x, y: -48 + height / 2))
}
context.strokePath()
context.restoreGState()

context.addPath(artPath)
context.setStrokeColor(color(1, 1, 1, 0.21))
context.setLineWidth(2)
context.strokePath()
context.restoreGState()

NSGraphicsContext.restoreGraphicsState()
let png = bitmap.representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: "\(output)/icon_1024x1024.png"))
print("Wrote \(output)/icon_1024x1024.png")
