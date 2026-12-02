import AppKit

// 寻光 AppIcon：Big Sur 圆角矩形网格 + “透镜里的光”。
// 设计要点：
//   1) 背景深墨蓝到紫，透镜处有一团暖光，形成“寻光”的叙事；
//   2) 前景只有放大镜轮廓 + 镜片里的光核，16px 下仍是“搜索”的剪影；
//   3) 不用文字，避免小尺寸糊成一团；
//   4) 圆角矩形按 824/1024 内容区、185 半径，贴近系统图标网格。
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/icon_1024.png"
let S: CGFloat = 1024
// 固定 1024×1024 像素，避免 Retina 下 lockFocus 变成 2048
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
let graphics = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
// 位图上下文默认原点在左上，翻成 AppKit 的“左下为原点、y 向上”
graphics.cgContext.translateBy(x: 0, y: S)
graphics.cgContext.scaleBy(x: 1, y: -1)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
}

// MARK: 背景圆角矩形

let content = NSRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: content, xRadius: 185, yRadius: 185)

// 投影：让图标从 Dock 上“浮”起来
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = color(0, 0, 0, 0.38)
shadow.shadowBlurRadius = 34
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.set()
color(0.05, 0.07, 0.16).setFill()
squircle.fill()
NSGraphicsContext.restoreGraphicsState()

// 背景渐变
NSGraphicsContext.saveGraphicsState()
squircle.addClip()
NSGradient(
    starting: color(0.055, 0.086, 0.212),
    ending: color(0.153, 0.098, 0.345)
)!.draw(in: content, angle: -78)

// 透镜位置的暖光晕
let lensCenter = NSPoint(x: 452, y: 596)
let glowRadius: CGFloat = 360
NSGradient(
    colors: [color(1.0, 0.72, 0.31, 0.30), color(1.0, 0.62, 0.22, 0.10), color(1.0, 0.6, 0.2, 0.0)]
)!.draw(
    fromCenter: NSPoint(x: lensCenter.x, y: lensCenter.y + 10),
    radius: 10,
    toCenter: lensCenter,
    radius: glowRadius,
    options: []
)

// 顶部微高光，避免大面积纯色发闷
NSGradient(
    colors: [color(1, 1, 1, 0.16), color(1, 1, 1, 0.0)]
)!.draw(in: NSRect(x: 100, y: 620, width: 824, height: 304), angle: -90)
NSGraphicsContext.restoreGraphicsState()

// MARK: 手柄

let handleStart = NSPoint(x: 596, y: 452)
let handleEnd = NSPoint(x: 786, y: 262)
let handleWidth: CGFloat = 62
let dx = handleEnd.x - handleStart.x
let dy = handleEnd.y - handleStart.y
let length = (dx * dx + dy * dy).squareRoot()
let angle = atan2(dy, dx) * 180 / .pi

NSGraphicsContext.saveGraphicsState()
let handleTransform = NSAffineTransform()
handleTransform.translateX(by: (handleStart.x + handleEnd.x) / 2, yBy: (handleStart.y + handleEnd.y) / 2)
handleTransform.rotate(byDegrees: angle)
handleTransform.concat()
let capsule = NSBezierPath(
    roundedRect: NSRect(
        x: -length / 2 - handleWidth / 2,
        y: -handleWidth / 2,
        width: length + handleWidth,
        height: handleWidth
    ),
    xRadius: handleWidth / 2,
    yRadius: handleWidth / 2
)
NSGradient(
    starting: color(1.0, 0.95, 0.82),
    ending: color(1.0, 0.72, 0.33)
)!.draw(in: capsule, angle: -60)
NSGraphicsContext.restoreGraphicsState()

// MARK: 镜框（圆环，偶奇填充 + 渐变）

let ringOuter: CGFloat = 202
let ringInner: CGFloat = 156
let ring = NSBezierPath()
ring.appendOval(in: NSRect(
    x: lensCenter.x - ringOuter, y: lensCenter.y - ringOuter,
    width: ringOuter * 2, height: ringOuter * 2
))
ring.appendOval(in: NSRect(
    x: lensCenter.x - ringInner, y: lensCenter.y - ringInner,
    width: ringInner * 2, height: ringInner * 2
))
ring.windingRule = .evenOdd

// 环下方的暗边，增加厚度
NSGraphicsContext.saveGraphicsState()
let ringShadow = NSShadow()
ringShadow.shadowColor = color(0, 0, 0, 0.35)
ringShadow.shadowBlurRadius = 18
ringShadow.shadowOffset = NSSize(width: 0, height: -6)
ringShadow.set()
color(0.9, 0.75, 0.45).setFill()
ring.fill()
NSGraphicsContext.restoreGraphicsState()

NSGradient(
    colors: [color(1, 1, 1), color(1.0, 0.93, 0.76), color(1.0, 0.78, 0.42)]
)!.draw(in: ring, angle: -55)

// MARK: 镜片里的光

let coreRadius: CGFloat = 138
NSGradient(
    colors: [
        color(1, 0.98, 0.90, 0.98),
        color(1, 0.82, 0.45, 0.75),
        color(1, 0.66, 0.26, 0.0)
    ]
)!.draw(
    fromCenter: lensCenter,
    radius: 6,
    toCenter: lensCenter,
    radius: coreRadius,
    options: []
)

// 光核
NSGradient(
    colors: [color(1, 1, 1, 1), color(1, 0.96, 0.84, 0.9), color(1, 0.9, 0.66, 0.0)]
)!.draw(
    fromCenter: NSPoint(x: lensCenter.x - 4, y: lensCenter.y + 6),
    radius: 4,
    toCenter: lensCenter,
    radius: 84,
    options: []
)

// 镜面高光：左上角一小段弧
let highlight = NSBezierPath()
highlight.appendArc(
    withCenter: lensCenter,
    radius: ringInner - 22,
    startAngle: 108,
    endAngle: 168
)
highlight.lineWidth = 12
highlight.lineCapStyle = .round
color(1, 1, 1, 0.55).setStroke()
highlight.stroke()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write(Data("icon render failed\n".utf8))
    exit(1)
}
try! png.write(to: URL(fileURLWithPath: out))
