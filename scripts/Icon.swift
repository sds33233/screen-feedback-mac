// Original Screen Feedback mark. Generate every icon size from vector geometry.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ rgb: Int, alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat((rgb >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: channels + [alpha])!
}

func render(size: Int) throws -> Data {
    let scale = CGFloat(size) / 1024
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: scale, y: -scale)

    func round(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
               cornerWidth: r, cornerHeight: r, transform: nil)
    }
    func gradient(_ shape: CGPath, from: CGPoint, to: CGPoint, _ colors: [CGColor]) {
        context.saveGState()
        context.addPath(shape)
        context.clip()
        let ramp = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
        context.drawLinearGradient(ramp, start: from, end: to,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }
    func fill(_ shape: CGPath, _ ink: CGColor, lift: CGFloat = 0) {
        context.saveGState()
        if lift > 0 {
            context.setShadow(offset: CGSize(width: 0, height: -lift * scale),
                              blur: 1.65 * scale * lift, color: color(0x0B1649, alpha: 0.34))
        }
        context.setFillColor(ink)
        context.addPath(shape)
        context.fillPath()
        context.restoreGState()
    }

    let tile = round(100, 100, 824, 824, 190)
    fill(tile, color(0x2447B3), lift: 16)
    gradient(tile, from: CGPoint(x: 296, y: 86), to: CGPoint(x: 720, y: 930),
             [color(0x27D4DD), color(0x1971EE), color(0x3130A1)])
    let bubble = CGMutablePath()
    bubble.move(to: CGPoint(x: 350, y: 258))
    bubble.addLine(to: CGPoint(x: 658, y: 258))
    bubble.addCurve(to: CGPoint(x: 790, y: 390), control1: CGPoint(x: 756, y: 258), control2: CGPoint(x: 790, y: 292))
    bubble.addLine(to: CGPoint(x: 790, y: 544))
    bubble.addCurve(to: CGPoint(x: 658, y: 676), control1: CGPoint(x: 790, y: 642), control2: CGPoint(x: 756, y: 676))
    bubble.addLine(to: CGPoint(x: 487, y: 676))
    bubble.addLine(to: CGPoint(x: 346, y: 778))
    bubble.addQuadCurve(to: CGPoint(x: 313, y: 752), control: CGPoint(x: 300, y: 809))
    bubble.addLine(to: CGPoint(x: 331, y: 675))
    bubble.addCurve(to: CGPoint(x: 218, y: 544), control1: CGPoint(x: 253, y: 667), control2: CGPoint(x: 218, y: 630))
    bubble.addLine(to: CGPoint(x: 218, y: 390))
    bubble.addCurve(to: CGPoint(x: 350, y: 258), control1: CGPoint(x: 218, y: 292), control2: CGPoint(x: 252, y: 258))
    bubble.closeSubpath()
    fill(bubble, color(0xE4F4FF), lift: 24)
    gradient(bubble, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 524, y: 781),
             [color(0xFFFFFF), color(0xC7EDFF)])
    for (i, h) in [88, 186, 268, 156, 90].enumerated() {
        let bar = round(301 + CGFloat(i) * 86, 465 - CGFloat(h) / 2, 54, CGFloat(h), 27)
        gradient(bar, from: CGPoint(x: 294, y: 331), to: CGPoint(x: 631, y: 589),
                 [color(0x06B4D6), color(0x2949DE)])
    }

    // A diagonal highlighter crosses the lower edge of the waveform bubble.
    context.saveGState()
    context.translateBy(x: 505, y: 794)
    context.rotate(by: -.pi / 4)
    let pen = CGMutablePath()
    pen.move(to: CGPoint(x: 22, y: -15))
    pen.addLine(to: CGPoint(x: 121, y: -63))
    pen.addLine(to: CGPoint(x: 409, y: -63))
    pen.addQuadCurve(to: CGPoint(x: 450, y: -22), control: CGPoint(x: 450, y: -63))
    pen.addLine(to: CGPoint(x: 450, y: 22))
    pen.addQuadCurve(to: CGPoint(x: 409, y: 63), control: CGPoint(x: 450, y: 63))
    pen.addLine(to: CGPoint(x: 121, y: 63))
    pen.addLine(to: CGPoint(x: 22, y: 15))
    pen.addQuadCurve(to: CGPoint(x: 22, y: -15), control: CGPoint(x: -10, y: 0))
    pen.closeSubpath()
    fill(pen, color(0xFE8C39), lift: 15)
    gradient(pen, from: CGPoint(x: 121, y: -63), to: CGPoint(x: 121, y: 63),
             [color(0xFFCB5C), color(0xFF9341), color(0xFF5F3A)])
    context.addPath(pen)
    context.clip()
    fill(round(0, -64, 116, 128, 0), color(0xFFE7BB))
    fill(round(0, -64, 52, 128, 0), color(0x172E71))
    fill(round(335, -64, 19, 128, 0), color(0xFFF6E6))
    context.restoreGState()

    let data = NSMutableData()
    guard let image = context.makeImage(),
          let png = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(png, image, nil)
    guard CGImageDestinationFinalize(png) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
}

// Store the 1x and 2x PNGs as standard ICNS chunks. No GUI tools are needed.
func chunk(_ type: String, _ bytes: Data) -> Data {
    var result = Data(type.utf8)
    var length = UInt32(bytes.count + 8).bigEndian
    withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
    result.append(bytes)
    return result
}
let variants = [
    ("icp4", 16), ("ic11", 32), ("icp5", 32), ("ic12", 64),
    ("ic07", 128), ("ic13", 256), ("ic08", 256), ("ic14", 512),
    ("ic09", 512), ("ic10", 1024)
]
var contents = Data()
for (tag, size) in variants {
    contents.append(chunk(tag, try render(size: size)))
}
let file = URL(fileURLWithPath: CommandLine.arguments[1])
try chunk("icns", contents).write(to: file, options: .atomic)
