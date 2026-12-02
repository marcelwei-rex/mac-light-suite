import AppKit
import Foundation

// 用法: icon-from-png.swift <输入图> <输出 1024 PNG> [--no-mask]
let args = CommandLine.arguments
guard args.count >= 3 else {
    FileHandle.standardError.write(Data("usage: icon-from-png.swift <in.png> <out.png> [--no-mask]\n".utf8))
    exit(1)
}
let mask = !args.contains("--no-mask")
guard let source = NSImage(contentsOfFile: args[1]) else {
    FileHandle.standardError.write(Data("读不到输入图: \(args[1])\n".utf8))
    exit(2)
}

let canvas = 1024
let art = CGRect(x: 100, y: 100, width: 824, height: 824)
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: canvas, pixelsHigh: canvas,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { exit(3) }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
guard let ctx = NSGraphicsContext.current?.cgContext else { exit(4) }
ctx.clear(CGRect(x: 0, y: 0, width: canvas, height: canvas))

let path = CGPath(roundedRect: art, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26,
              color: NSColor.black.withAlphaComponent(0.28).cgColor)
ctx.addPath(path)
ctx.setFillColor(NSColor.black.cgColor)
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
if mask {
    ctx.addPath(path)
    ctx.clip()
} else {
    ctx.clip(to: art)
}
source.draw(in: art, from: .zero, operation: .sourceOver, fraction: 1.0)
// 顶部高光
if mask {
    let glow = NSColor.white.withAlphaComponent(0.08).cgColor
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.setFillColor(glow)
    ctx.fill(CGRect(x: art.minX, y: art.maxY - art.height * 0.38, width: art.width, height: art.height * 0.38))
    ctx.restoreGState()
}
ctx.restoreGState()
NSGraphicsContext.restoreGraphicsState()

guard let data = rep.representation(using: .png, properties: [:]) else { exit(5) }
try data.write(to: URL(fileURLWithPath: args[2]))
print(args[2])
