import AppKit
import SwiftUI

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = output.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    let components = [16, 8, 0].map { CGFloat((rgb >> $0) & 0xff) / 255 }
    return CGColor(colorSpace: sRGB, components: components + [alpha])!
}

func drawIcon(_ context: CGContext, pixels: Int) {
    // The artwork uses a 128-unit grid. Quartz shadows are specified in device pixels.
    let scale = CGFloat(pixels) / 128
    context.scaleBy(x: scale, y: scale)
    let small = pixels <= 32

    func gradient(_ path: CGPath, _ colors: [CGColor], start: CGPoint, end: CGPoint) {
        context.saveGState()
        context.addPath(path)
        context.clip()
        let fill = CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: nil)!
        context.drawLinearGradient(fill, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    func plate(_ rect: CGRect, radius: CGFloat, colors: [CGColor], shadow: CGFloat = 0, slant: CGFloat = 0) {
        let path = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
        if shadow > 0 {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -shadow * scale),
                              blur: 2 * shadow * scale, color: color(0x09144D, 0.42))
            context.addPath(path)
            context.setFillColor(colors[0])
            context.fillPath()
            context.restoreGState()
        }
        let top = CGPoint(x: rect.midX - slant, y: rect.maxY)
        let bottom = CGPoint(x: rect.midX + slant, y: rect.minY)
        gradient(path, colors, start: top, end: bottom)
        if !small {
            let rim = path.copy(strokingWithWidth: 0.8, lineCap: .round, lineJoin: .round, miterLimit: 1)
            gradient(rim, [color(0xFFFFFF, 0.36), color(0xFFFFFF, 0.06), color(0x07164E, 0.08)],
                     start: top, end: bottom)
        }
    }

    // At Finder's smallest sizes, give the key more space and align its edges to pixels.
    let base = CGRect(x: 12, y: 12, width: 104, height: 104)
    let body = small ? CGRect(x: 24, y: 24, width: 80, height: 80) : CGRect(x: 26, y: 30, width: 76, height: 68)
    plate(small ? base.insetBy(dx: -4, dy: -4) : base, radius: 24,
          colors: [color(0x32A0FF), color(0x1C59FA), color(0x3020BB)], shadow: 2, slant: 19)
    plate(body, radius: 16,
          colors: [color(0xEEF8FF), color(0xC0DEFF), color(0x8BA5EB)], shadow: 4)
    plate(body.divided(atDistance: small ? 8 : 7, from: .minYEdge).remainder, radius: 16,
          colors: [color(0xFFFFFF), color(0xFAFCFF), color(0xDFEDFF)], slant: 8)

    // The crossbar of the A continues through its right stem into the switch arrow.
    let glyph = CGMutablePath()
    if small {
        glyph.addLines(between: [CGPoint(x: 36, y: 44), CGPoint(x: 52, y: 92), CGPoint(x: 68, y: 44)])
        glyph.addLines(between: [CGPoint(x: 42, y: 60), CGPoint(x: 92, y: 60)])
        glyph.addLines(between: [CGPoint(x: 81, y: 71), CGPoint(x: 92, y: 60), CGPoint(x: 81, y: 49)])
    } else {
        glyph.addLines(between: [CGPoint(x: 40, y: 50), CGPoint(x: 53.5, y: 85), CGPoint(x: 67, y: 50)])
        glyph.addLines(between: [CGPoint(x: 45, y: 62), CGPoint(x: 90, y: 62)])
        glyph.addLines(between: [CGPoint(x: 80, y: 72), CGPoint(x: 90, y: 62), CGPoint(x: 80, y: 52)])
    }
    let mark = glyph.copy(strokingWithWidth: small ? 8.5 : 8, lineCap: .round, lineJoin: .round, miterLimit: 1)
    gradient(mark, [color(0x1959F7), color(0x3026BF)],
             start: CGPoint(x: 64, y: 89), end: CGPoint(x: 64, y: 46))
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        drawIcon(context, pixels: pixels)
        let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", output.appendingPathComponent("AppIcon.icns").path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
try FileManager.default.removeItem(at: iconset)
