import AppKit

// TabExplorer 图标：清爽的 Chrome 式顶部多标签文件夹窗口，青蓝渐变。
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/icon_1024.png"
let S: CGFloat = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
let graphics = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
}

let content = NSRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: content, xRadius: 188, yRadius: 188)

NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = color(0, 0, 0, 0.32)
shadow.shadowBlurRadius = 28
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.set()
color(0.05, 0.14, 0.28).setFill()
squircle.fill()
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.saveGraphicsState()
squircle.addClip()
NSGradient(
    starting: color(0.08, 0.45, 0.85),
    ending: color(0.04, 0.68, 0.68)
)!.draw(in: content, angle: -55)
NSGraphicsContext.restoreGraphicsState()

// 窗口主体
let window = NSRect(x: 184, y: 218, width: 656, height: 540)
let windowPath = NSBezierPath(roundedRect: window, xRadius: 72, yRadius: 72)
NSGraphicsContext.saveGraphicsState()
let winShadow = NSShadow()
winShadow.shadowColor = color(0, 0, 0, 0.28)
winShadow.shadowBlurRadius = 24
winShadow.shadowOffset = NSSize(width: 0, height: -12)
winShadow.set()
color(0.98, 0.99, 1.0, 0.98).setFill()
windowPath.fill()
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.saveGraphicsState()
windowPath.addClip()

// 顶部 Chrome 标签栏
let tabStripRect = NSRect(x: window.minX, y: window.maxY - 126, width: window.width, height: 126)
color(0.86, 0.92, 0.97).setFill()
tabStripRect.fill()

// 最左侧 + 按钮圆圈
let plusRect = NSRect(x: window.minX + 34, y: window.maxY - 96, width: 64, height: 64)
color(0.08, 0.48, 0.82, 0.22).setFill()
NSBezierPath(ovalIn: plusRect).fill()
color(0.06, 0.40, 0.74).setFill()
NSBezierPath(roundedRect: NSRect(x: plusRect.midX - 18, y: plusRect.midY - 5, width: 36, height: 10), xRadius: 5, yRadius: 5).fill()
NSBezierPath(roundedRect: NSRect(x: plusRect.midX - 5, y: plusRect.midY - 18, width: 10, height: 36), xRadius: 5, yRadius: 5).fill()

// 三个顶部标签（第一个激活，与正文融为一体）
let tabW: CGFloat = 166
let tabH: CGFloat = 94
let tabY = window.maxY - 126
for idx in 0..<3 {
    let x = window.minX + 120 + CGFloat(idx) * (tabW + 14)
    let tab = NSBezierPath(roundedRect: NSRect(x: x, y: tabY - 12, width: tabW, height: tabH + 12), xRadius: 26, yRadius: 26)
    (idx == 0 ? color(0.98, 0.99, 1.0) : color(0.98, 0.99, 1.0, 0.55)).setFill()
    tab.fill()
}

// 地址栏胶囊
let addrRect = NSRect(x: window.minX + 36, y: window.maxY - 216, width: window.width - 72, height: 58)
color(0.91, 0.95, 0.98).setFill()
NSBezierPath(roundedRect: addrRect, xRadius: 29, yRadius: 29).fill()

// 双栏分割纹理
let bodyTop = window.maxY - 252
let leftCol = NSRect(x: window.minX + 36, y: window.minY + 38, width: 276, height: bodyTop - (window.minY + 38))
let rightCol = NSRect(x: window.midX + 16, y: window.minY + 38, width: 276, height: bodyTop - (window.minY + 38))
for col in [leftCol, rightCol] {
    color(0.08, 0.45, 0.85, 0.08).setFill()
    NSBezierPath(roundedRect: col, xRadius: 24, yRadius: 24).fill()
    for row in 0..<3 {
        let rowY = col.maxY - 68 - CGFloat(row) * 76
        color(0.08, 0.45, 0.85, row == 0 ? 0.30 : 0.16).setFill()
        NSBezierPath(roundedRect: NSRect(x: col.minX + 20, y: rowY, width: col.width - 40, height: 42), xRadius: 12, yRadius: 12).fill()
    }
}

NSGraphicsContext.restoreGraphicsState()
graphics.flushGraphics()
NSGraphicsContext.restoreGraphicsState()

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")

if CommandLine.arguments.count > 2 {
    let icnsOut = CommandLine.arguments[2]
    let masterImage = NSImage(size: NSSize(width: 1024, height: 1024))
    masterImage.addRepresentation(rep)

    func renderPNG(pixels: Int) -> Data {
        let r = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        r.size = NSSize(width: pixels, height: pixels)
        let ctx = NSGraphicsContext(bitmapImageRep: r)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        masterImage.draw(
            in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
            from: NSRect(x: 0, y: 0, width: 1024, height: 1024),
            operation: .copy,
            fraction: 1.0
        )
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return r.representation(using: .png, properties: [:])!
    }

    let entries: [(String, Int)] = [
        ("icp4", 16),
        ("icp5", 32),
        ("ic11", 32),
        ("icp6", 64),
        ("ic12", 64),
        ("ic07", 128),
        ("ic13", 256),
        ("ic08", 256),
        ("ic14", 512),
        ("ic09", 512),
        ("ic10", 1024),
    ]

    var body = Data()
    for (tag, px) in entries {
        let png = renderPNG(pixels: px)
        body.append(contentsOf: tag.utf8)
        var chunkLen = UInt32(png.count + 8).bigEndian
        withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
        body.append(png)
    }

    var icns = Data("icns".utf8)
    var totalLen = UInt32(body.count + 8).bigEndian
    withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
    icns.append(body)
    try! icns.write(to: URL(fileURLWithPath: icnsOut))
    print("wrote \(icnsOut)")
}
