// 掠影 (KuaiTu v2) — 与「寻光」「折页」成套的轻量极速看图工具
// 双击秒开 → 方向键飞快翻图，滚轮/双击缩放，R/H/V 旋转翻转，⌘S 保存，⌘C 复制，Delete 删，⌘Z 撤销。

import Cocoa
import ImageIO
import UniformTypeIdentifiers

// MARK: - 常量与排序

private let kImageExtensions: Set<String> = [
    "jpg", "jpeg", "jpe", "jfif", "png",
    "heic", "heif", "webp", "gif", "bmp",
    "tif", "tiff", "avif",
    "svg", "ico", "icns",
    "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf"
]

private let kReadOnlyFormats: Set<String> = [
    "gif", "svg", "ico", "icns", "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf"
]

enum SortMode: String {
    case name
    case modifiedNewestFirst

    var label: String {
        switch self {
        case .name: return "按文件名"
        case .modifiedNewestFirst: return "按修改时间（最新在前）"
        }
    }

    var toggled: SortMode {
        self == .name ? .modifiedNewestFirst : .name
    }
}

enum Theme {
    static let canvas: NSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(calibratedWhite: 0.11, alpha: 1)
            : NSColor(calibratedWhite: 0.92, alpha: 1)
    }

    static let filmstrip: NSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(calibratedWhite: 0.16, alpha: 1)
            : NSColor(calibratedWhite: 0.87, alpha: 1)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - 目录扫描与格式化

private func imageURLs(in directory: URL, sortMode: SortMode) -> [URL] {
    let fm = FileManager.default
    let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
    guard let items = try? fm.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
    ) else { return [] }

    let filtered = items.filter { url in
        let isReg = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        return isReg && kImageExtensions.contains(url.pathExtension.lowercased())
    }

    switch sortMode {
    case .name:
        return filtered.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    case .modifiedNewestFirst:
        return filtered.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
        }
    }
}

private func formatByteSize(_ bytes: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f.string(fromByteCount: bytes)
}

// MARK: - 图片元数据 / EXIF

struct ImageInfoSummary {
    let fileName: String
    let folderPath: String
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSizeBytes: Int64
    let formatName: String
    let colorProfile: String?
    let cameraModel: String?
    let lensModel: String?
    let exposureLine: String?
    let dateText: String?

    var shortDimensions: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "" }
        return "\(pixelWidth)×\(pixelHeight)"
    }

    var shortFileSize: String {
        fileSizeBytes > 0 ? formatByteSize(fileSizeBytes) : ""
    }

    static func inspect(url: URL, fallbackSize: NSSize) -> ImageInfoSummary {
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey])
        let fileSize = Int64(vals?.fileSize ?? 0)
        let ext = url.pathExtension.uppercased()
        let formatName = vals?.localizedTypeDescription ?? (ext.isEmpty ? "图片" : ext)

        var pw = Int(round(fallbackSize.width))
        var ph = Int(round(fallbackSize.height))
        var colorProfile: String?
        var camera: String?
        var lens: String?
        var exposureLine: String?
        var captureDate: String?

        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            var rawW = props[kCGImagePropertyPixelWidth] as? Int ?? pw
            var rawH = props[kCGImagePropertyPixelHeight] as? Int ?? ph
            if let orient = props[kCGImagePropertyOrientation] as? Int, [5, 6, 7, 8].contains(orient) {
                swap(&rawW, &rawH)
            }
            if rawW > 0, rawH > 0 {
                pw = rawW
                ph = rawH
            }
            colorProfile = props[kCGImagePropertyProfileName] as? String
                ?? (props[kCGImagePropertyColorModel] as? String)

            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let model, !model.isEmpty {
                    if let make, !make.isEmpty, !model.lowercased().hasPrefix(make.lowercased()) {
                        camera = "\(make) \(model)"
                    } else {
                        camera = model
                    }
                }
            }

            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                lens = exif[kCGImagePropertyExifLensModel] as? String
                captureDate = exif[kCGImagePropertyExifDateTimeOriginal] as? String
                var parts: [String] = []
                if let fl = exif[kCGImagePropertyExifFocalLength] as? Double {
                    parts.append(String(format: "%.0fmm", fl))
                }
                if let fnum = exif[kCGImagePropertyExifFNumber] as? Double {
                    parts.append(String(format: "f/%.1f", fnum))
                }
                if let exp = exif[kCGImagePropertyExifExposureTime] as? Double, exp > 0 {
                    if exp >= 1.0 {
                        parts.append(String(format: "%.1fs", exp))
                    } else {
                        parts.append("1/\(Int(round(1.0 / exp)))s")
                    }
                }
                if let isos = exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], let iso = isos.first {
                    parts.append("ISO \(iso)")
                }
                if !parts.isEmpty {
                    exposureLine = parts.joined(separator: "  ·  ")
                }
            }
        }

        if captureDate == nil, let mod = vals?.contentModificationDate {
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm:ss"
            captureDate = df.string(from: mod)
        }

        let folder = url.deletingLastPathComponent().path.replacingOccurrences(
            of: FileManager.default.homeDirectoryForCurrentUser.path,
            with: "~"
        )

        return ImageInfoSummary(
            fileName: url.lastPathComponent,
            folderPath: folder,
            pixelWidth: pw,
            pixelHeight: ph,
            fileSizeBytes: fileSize,
            formatName: formatName,
            colorProfile: colorProfile,
            cameraModel: camera,
            lensModel: lens,
            exposureLine: exposureLine,
            dateText: captureDate
        )
    }
}

// MARK: - 图片缓存与异步解码

final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSURL, NSImage>()
    private let decodeQueue = DispatchQueue(label: "lueying.decode", qos: .userInitiated, attributes: .concurrent)
    private let prefetchQueue = DispatchQueue(label: "lueying.prefetch", qos: .utility, attributes: .concurrent)

    private init() {
        cache.countLimit = 18
        cache.totalCostLimit = 640 * 1024 * 1024
    }

    func cached(_ url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func forget(_ url: URL) {
        cache.removeObject(forKey: url as NSURL)
    }

    /// 同步解码（用于预取和后台线程）：支持 GIF 动画、SVG 矢量、EXIF 自动纠偏和 RAW/HEIC/AVIF
    func loadSync(_ url: URL) -> NSImage? {
        if let hit = cached(url) { return hit }

        var image: NSImage?
        let ext = url.pathExtension.lowercased()

        if ext == "gif" {
            image = NSImage(contentsOf: url)
        } else if ext == "svg" {
            if let svg = NSImage(contentsOf: url), svg.size.width > 0, svg.size.height > 0 {
                let scale: CGFloat = svg.size.width < 1000 ? max(1.0, 1200.0 / max(svg.size.width, svg.size.height)) : 1.0
                let target = NSSize(width: round(svg.size.width * scale), height: round(svg.size.height * scale))
                if let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(target.width),
                    pixelsHigh: Int(target.height),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ) {
                    rep.size = target
                    NSGraphicsContext.saveGraphicsState()
                    if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                        NSGraphicsContext.current = ctx
                        ctx.imageInterpolation = .high
                        svg.draw(in: NSRect(origin: .zero, size: target))
                        ctx.flushGraphics()
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    let raster = NSImage(size: target)
                    raster.addRepresentation(rep)
                    image = raster
                } else {
                    image = svg
                }
            }
        } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 9000,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }

        if image == nil {
            image = NSImage(contentsOf: url)
        }
        if let image {
            let cost = Int(max(1, image.size.width) * max(1, image.size.height) * 4)
            cache.setObject(image, forKey: url as NSURL, cost: cost)
        }
        return image
    }

    func loadAsync(_ url: URL, completion: @escaping (NSImage?) -> Void) {
        if let hit = cached(url) {
            completion(hit)
            return
        }
        decodeQueue.async {
            let img = self.loadSync(url)
            DispatchQueue.main.async {
                completion(img)
            }
        }
    }

    func prefetch(_ urls: [URL]) {
        for url in urls where cached(url) == nil {
            prefetchQueue.async { _ = self.loadSync(url) }
        }
    }
}

final class Thumbnailer {
    static let shared = Thumbnailer()
    private let cache = NSCache<NSURL, NSImage>()

    private init() { cache.countLimit = 800 }

    func forget(_ url: URL) {
        cache.removeObject(forKey: url as NSURL)
    }

    func thumbnail(for url: URL, maxPixelSize: CGFloat) -> NSImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        if url.pathExtension.lowercased() == "svg" {
            guard let img = NSImage(contentsOf: url) else { return nil }
            cache.setObject(img, forKey: url as NSURL)
            return img
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize * 2,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

// MARK: - 居中 ClipView

final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        let size = document.frame.size
        if size.width < rect.width { rect.origin.x = (size.width - rect.width) / 2 }
        if size.height < rect.height { rect.origin.y = (size.height - rect.height) / 2 }
        return rect
    }
}

// MARK: - 画布（含透明棋盘格、缩放、拖拽、右键菜单）

final class ImageCanvasView: NSImageView {
    var keyHandler: ((NSEvent) -> Bool)?
    var zoomHandler: ((CGFloat, NSPoint) -> Void)?
    var toggleZoomHandler: ((NSPoint) -> Void)?
    var dropHandler: (([URL]) -> Void)?
    var contextMenuProvider: (() -> NSMenu)?

    var showCheckerboard: Bool = false {
        didSet { needsDisplay = true }
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if showCheckerboard, image != nil {
            drawCheckerboard(in: bounds)
        }
        super.draw(dirtyRect)
    }

    private var cachedPatternKey: String = ""
    private var cachedPatternColor: NSColor?

    private func drawCheckerboard(in rect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let mag = enclosingScrollView?.magnification ?? 1.0
        let tilePx = max(6, Int(round(12.0 / max(mag, 0.08))))
        let key = "\(isDark ? "d" : "l"):\(tilePx)"

        let patternColor: NSColor
        if key == cachedPatternKey, let cached = cachedPatternColor {
            patternColor = cached
        } else {
            let dim = tilePx * 2
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: dim,
                height: dim,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }

            let lightGray: CGFloat = isDark ? 0.24 : 0.96
            let darkGray: CGFloat = isDark ? 0.18 : 0.84
            ctx.setFillColor(red: lightGray, green: lightGray, blue: lightGray, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: dim, height: dim))
            ctx.setFillColor(red: darkGray, green: darkGray, blue: darkGray, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: tilePx, height: tilePx))
            ctx.fill(CGRect(x: tilePx, y: tilePx, width: tilePx, height: tilePx))

            guard let cg = ctx.makeImage() else { return }
            let img = NSImage(cgImage: cg, size: NSSize(width: dim, height: dim))
            patternColor = NSColor(patternImage: img)
            cachedPatternKey = key
            cachedPatternColor = patternColor
        }

        patternColor.setFill()
        rect.fill()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?()
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    // 拖拽平移
    private var lastPoint = NSPoint.zero
    private var panning = false

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            toggleZoomHandler?(convert(event.locationInWindow, from: nil))
            return
        }
        lastPoint = convert(event.locationInWindow, from: nil)
        panning = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard panning, let scrollView = enclosingScrollView else { return }
        let clipView = scrollView.contentView
        let point = convert(event.locationInWindow, from: nil)
        var origin = clipView.bounds.origin
        origin.x -= point.x - lastPoint.x
        origin.y -= point.y - lastPoint.y
        let constrained = clipView.constrainBoundsRect(NSRect(origin: origin, size: clipView.bounds.size))
        clipView.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(clipView)
        lastPoint = point
    }

    override func mouseUp(with event: NSEvent) {
        panning = false
    }

    // 鼠标滚轮缩放；触控板双指滚动留给平移
    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        let factor = pow(1.15, delta / 10.0)
        zoomHandler?(factor, convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        let factor = 1 + event.magnification
        zoomHandler?(factor, convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        toggleZoomHandler?(convert(event.locationInWindow, from: nil))
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        imageScaling = .scaleAxesIndependently
        imageFrameStyle = .none
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func urls(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        urls(from: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let found = urls(from: sender)
        guard !found.isEmpty else { return false }
        dropHandler?(found)
        return true
    }
}

// MARK: - 底部缩略图条（按 URL 缓存，删图/撤销不清空不闪烁）

final class FilmstripView: NSView {
    static let itemWidth: CGFloat = 68
    static let gap: CGFloat = 8
    static let inset: CGFloat = 10

    private(set) var files: [URL] = []

    var currentIndex: Int = 0 {
        didSet {
            guard oldValue != currentIndex else { return }
            needsDisplay = true
            scrollToCurrent()
        }
    }

    var onSelect: ((Int) -> Void)?

    private var thumbsByURL: [URL: NSImage] = [:]
    private var pendingURLs: Set<URL> = []
    private let queue = DispatchQueue(label: "lueying.thumbs", qos: .userInitiated, attributes: .concurrent)

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    func setFiles(_ newFiles: [URL], currentIndex: Int) {
        let keepSet = Set(newFiles)
        thumbsByURL = thumbsByURL.filter { keepSet.contains($0.key) }
        pendingURLs = pendingURLs.intersection(keepSet)
        self.files = newFiles
        self.currentIndex = currentIndex
        needsDisplay = true
    }

    func invalidateThumbnail(for url: URL) {
        thumbsByURL.removeValue(forKey: url)
        pendingURLs.remove(url)
        Thumbnailer.shared.forget(url)
        needsDisplay = true
    }

    var contentWidth: CGFloat {
        max(1, Self.inset * 2 + CGFloat(files.count) * (Self.itemWidth + Self.gap) - Self.gap)
    }

    private func itemRect(at index: Int) -> NSRect {
        let x = Self.inset + CGFloat(index) * (Self.itemWidth + Self.gap)
        return NSRect(x: x, y: (bounds.height - Self.itemWidth) / 2, width: Self.itemWidth, height: Self.itemWidth)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.filmstrip.setFill()
        dirtyRect.fill()

        guard !files.isEmpty else { return }

        let visible = dirtyRect.insetBy(dx: -Self.itemWidth, dy: 0)
        for index in files.indices {
            let rect = itemRect(at: index)
            guard rect.intersects(visible) else { continue }
            let url = files[index]

            let isCurrent = index == currentIndex
            if isCurrent {
                NSColor.controlAccentColor.withAlphaComponent(0.20).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: -3, dy: -3), xRadius: 8, yRadius: 8).fill()
            }

            NSColor.quaternaryLabelColor.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()

            if let thumb = thumbsByURL[url] {
                let target = aspectFit(size: thumb.size, into: rect.insetBy(dx: 2, dy: 2))
                thumb.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.medium])
            }

            if isCurrent {
                NSColor.controlAccentColor.setStroke()
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: -2.5, dy: -2.5), xRadius: 8, yRadius: 8)
                path.lineWidth = 2
                path.stroke()
            }
        }

        requestThumbnails(forVisible: visible)
    }

    private func aspectFit(size: NSSize, into rect: NSRect) -> NSRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale
        let h = size.height * scale
        return NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    private func requestThumbnails(forVisible visible: NSRect) {
        for index in files.indices {
            guard itemRect(at: index).intersects(visible) else { continue }
            let url = files[index]
            guard thumbsByURL[url] == nil, !pendingURLs.contains(url) else { continue }
            pendingURLs.insert(url)
            queue.async { [weak self] in
                let image = Thumbnailer.shared.thumbnail(for: url, maxPixelSize: Self.itemWidth)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pendingURLs.remove(url)
                    guard let image, let idx = self.files.firstIndex(of: url) else { return }
                    self.thumbsByURL[url] = image
                    self.setNeedsDisplay(self.itemRect(at: idx).insetBy(dx: -6, dy: -6))
                }
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        for index in files.indices where itemRect(at: index).insetBy(dx: -4, dy: -4).contains(point) {
            onSelect?(index)
            return
        }
    }

    func scrollToCurrent() {
        guard let scrollView = enclosingScrollView, files.indices.contains(currentIndex) else { return }
        let rect = itemRect(at: currentIndex).insetBy(dx: -Self.itemWidth, dy: 0)
        scrollView.contentView.scrollToVisible(rect)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

// MARK: - 边缘悬浮翻页按钮

final class EdgeNavButton: NSButton {
    init(symbol: String, tooltip: String) {
        super.init(frame: .zero)
        bezelStyle = .regularSquare
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 22
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        contentTintColor = .white
        toolTip = tooltip
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - EXIF 信息浮层卡

final class InfoOverlayView: NSVisualEffectView {
    private let textLabel = NSTextField(wrappingLabelWithString: "")
    private var lastSignature: String = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        textLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.isSelectable = false
        textLabel.isEditable = false
        textLabel.drawsBackground = false
        textLabel.isBordered = false
        textLabel.maximumNumberOfLines = 0
        textLabel.preferredMaxLayoutWidth = 288
        addSubview(textLabel)

        NSLayoutConstraint.activate([
            textLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            textLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            textLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            widthAnchor.constraint(equalToConstant: 316),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(with info: ImageInfoSummary?, zoomPercent: Int, transformHint: String?) {
        let sig = "\(info?.fileName ?? "")|\(info?.folderPath ?? "")|\(zoomPercent)|\(transformHint ?? "")"
        guard sig != lastSignature else { return }
        lastSignature = sig

        guard let info else {
            textLabel.attributedStringValue = NSAttributedString(string: "")
            return
        }

        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        para.tabStops = [NSTextTab(textAlignment: .left, location: 42)]
        para.headIndent = 42
        para.lineBreakMode = .byTruncatingMiddle

        let titlePara = NSMutableParagraphStyle()
        titlePara.paragraphSpacing = 6
        titlePara.lineBreakMode = .byTruncatingMiddle

        let result = NSMutableAttributedString()
        result.append(NSAttributedString(string: "\(info.fileName)\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: titlePara,
        ]))

        let mp = Double(info.pixelWidth * info.pixelHeight) / 1_000_000.0
        let dimStr = mp >= 0.1
            ? "\(info.pixelWidth) × \(info.pixelHeight)（\(String(format: "%.1f", mp)) MP）"
            : "\(info.pixelWidth) × \(info.pixelHeight)"

        var rows: [(String, String)] = [
            ("尺寸", dimStr),
            ("大小", "\(info.shortFileSize) · \(info.formatName)"),
            ("缩放", "\(zoomPercent)%（100% = 1:1 物理像素）"),
        ]
        if let profile = info.colorProfile { rows.append(("色彩", profile)) }
        if let date = info.dateText { rows.append(("时间", date)) }
        if let cam = info.cameraModel { rows.append(("相机", cam)) }
        if let lens = info.lensModel { rows.append(("镜头", lens)) }
        if let exp = info.exposureLine { rows.append(("参数", exp)) }
        if let transformHint { rows.append(("状态", transformHint)) }
        rows.append(("位置", info.folderPath))

        for (idx, (k, v)) in rows.enumerated() {
            let suffix = (idx + 1 < rows.count) ? "\n" : ""
            result.append(NSAttributedString(string: "\(k)\t", attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: para,
            ]))
            result.append(NSAttributedString(string: "\(v)\(suffix)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: para,
            ]))
        }

        textLabel.attributedStringValue = result
    }
}

// MARK: - 主视图控制器

final class ViewerViewController: NSViewController {
    private let scrollView = NSScrollView()
    private let canvas = ImageCanvasView(frame: .zero)
    private let filmstrip = FilmstripView(frame: .zero)
    private let filmstripScroll = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "把图片拖到这里，或按 ⌘O 打开")
    private let infoOverlay = InfoOverlayView(frame: .zero)
    private let toastContainer = NSVisualEffectView(frame: .zero)
    private let toastLabel = NSTextField(labelWithString: "")
    private let prevEdgeButton = EdgeNavButton(symbol: "chevron.left", tooltip: "上一张 (←)")
    private let nextEdgeButton = EdgeNavButton(symbol: "chevron.right", tooltip: "下一张 (→)")

    private var filmstripHeight: NSLayoutConstraint!
    private var toastHideWork: DispatchWorkItem?
    private var hoverTrackingArea: NSTrackingArea?

    private var files: [URL] = []
    private var index: Int = 0
    private var currentOriginal: NSImage?
    private var currentInfo: ImageInfoSummary?
    private var loadGeneration: UInt64 = 0

    // 变换状态（R / ⇧R / H / V + ⌘S 真正保存）
    private var quarterTurns: Int = 0
    private var flipHorizontal: Bool = false
    private var flipVertical: Bool = false

    // 撤销删除栈
    private struct TrashedRecord {
        let originalURL: URL
        let trashURL: URL
        let originalIndex: Int
    }
    private var undoTrashStack: [TrashedRecord] = []

    private enum ZoomMode { case fit, actual, custom }
    private var zoomMode: ZoomMode = .fit
    private var adjustingMagnification = false
    private var fullScreenTransition = false

    private(set) var sortMode: SortMode = {
        let raw = UserDefaults.standard.string(forKey: "LueYingSortMode") ?? SortMode.name.rawValue
        return SortMode(rawValue: raw) ?? .name
    }()

    private(set) var isPinned: Bool = false
    private(set) var infoVisible: Bool = false

    var filmstripVisible = true {
        didSet {
            filmstripScroll.isHidden = !filmstripVisible
            filmstripHeight.constant = filmstripVisible ? 78 : 0
            view.layoutSubtreeIfNeeded()
        }
    }

    var onToolbarStateChanged: (() -> Void)?

    private var currentURL: URL? { files[safe: index] }
    var fileCount: Int { files.count }
    var currentMagnification: CGFloat { scrollView.magnification }
    var canUndoTrash: Bool { !undoTrashStack.isEmpty }
    var hasUnsavedTransform: Bool { (quarterTurns % 4 != 0) || flipHorizontal || flipVertical }
    var showCheckerboard: Bool { canvas.showCheckerboard }

    private var backingScale: CGFloat {
        max(view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0, 1.0)
    }

    /// 1:1 物理像素对应的 magnification（Retina 2x 屏上为 0.5，画面 100% 锐利不发虚）
    private var oneToOneMagnification: CGFloat {
        1.0 / backingScale
    }

    var displayZoomPercent: Int {
        Int(round(scrollView.magnification * backingScale * 100))
    }

    // MARK: 生命周期

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760))
        container.wantsLayer = true
        view = container

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.allowsMagnification = true
        scrollView.backgroundColor = Theme.canvas
        scrollView.drawsBackground = true
        scrollView.borderType = .noBorder
        scrollView.contentView = CenteringClipView()
        scrollView.documentView = canvas
        scrollView.minMagnification = 0.02
        scrollView.maxMagnification = 12

        canvas.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        canvas.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        canvas.zoomHandler = { [weak self] factor, point in self?.zoom(by: factor, at: point) }
        canvas.toggleZoomHandler = { [weak self] point in self?.toggleZoom(at: point) }
        canvas.dropHandler = { [weak self] urls in self?.open(urls.first) }
        canvas.contextMenuProvider = { [weak self] in self?.buildContextMenu() ?? NSMenu() }

        filmstripScroll.translatesAutoresizingMaskIntoConstraints = false
        filmstripScroll.hasVerticalScroller = false
        filmstripScroll.hasHorizontalScroller = false
        filmstripScroll.drawsBackground = false
        filmstripScroll.documentView = filmstrip
        filmstrip.onSelect = { [weak self] newIndex in self?.go(to: newIndex) }

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center

        infoOverlay.translatesAutoresizingMaskIntoConstraints = false
        infoOverlay.isHidden = true

        toastContainer.translatesAutoresizingMaskIntoConstraints = false
        toastContainer.material = .hudWindow
        toastContainer.blendingMode = .withinWindow
        toastContainer.state = .active
        toastContainer.wantsLayer = true
        toastContainer.layer?.cornerRadius = 15
        toastContainer.alphaValue = 0

        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        toastLabel.textColor = .labelColor
        toastContainer.addSubview(toastLabel)

        prevEdgeButton.translatesAutoresizingMaskIntoConstraints = false
        prevEdgeButton.target = self
        prevEdgeButton.action = #selector(showPreviousImageAction)

        nextEdgeButton.translatesAutoresizingMaskIntoConstraints = false
        nextEdgeButton.target = self
        nextEdgeButton.action = #selector(showNextImageAction)

        container.addSubview(scrollView)
        container.addSubview(filmstripScroll)
        container.addSubview(emptyLabel)
        container.addSubview(prevEdgeButton)
        container.addSubview(nextEdgeButton)
        container.addSubview(infoOverlay)
        container.addSubview(toastContainer)

        filmstripHeight = filmstripScroll.heightAnchor.constraint(equalToConstant: 78)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: filmstripScroll.topAnchor),

            filmstripScroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            filmstripScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            filmstripScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            filmstripHeight,

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            prevEdgeButton.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 16),
            prevEdgeButton.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            prevEdgeButton.widthAnchor.constraint(equalToConstant: 44),
            prevEdgeButton.heightAnchor.constraint(equalToConstant: 44),

            nextEdgeButton.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -16),
            nextEdgeButton.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            nextEdgeButton.widthAnchor.constraint(equalToConstant: 44),
            nextEdgeButton.heightAnchor.constraint(equalToConstant: 44),

            infoOverlay.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 14),
            infoOverlay.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -14),

            toastContainer.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            toastContainer.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -18),
            toastContainer.heightAnchor.constraint(equalToConstant: 30),

            toastLabel.leadingAnchor.constraint(equalTo: toastContainer.leadingAnchor, constant: 14),
            toastLabel.trailingAnchor.constraint(equalTo: toastContainer.trailingAnchor, constant: -14),
            toastLabel.centerYAnchor.constraint(equalTo: toastContainer.centerYAnchor),
        ])

        updateEmptyState()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        filmstrip.setFrameSize(NSSize(width: filmstrip.contentWidth, height: 78))
        installHoverTracking()
        guard !fullScreenTransition else { return }
        if zoomMode == .fit, !adjustingMagnification {
            applyFit()
        } else {
            recenter()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        let center = NotificationCenter.default
        if let window = view.window {
            center.addObserver(self, selector: #selector(willToggleFullScreen), name: NSWindow.willEnterFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(willToggleFullScreen), name: NSWindow.willExitFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(didToggleFullScreen), name: NSWindow.didEnterFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(didToggleFullScreen), name: NSWindow.didExitFullScreenNotification, object: window)
        }
    }

    private func installHoverTracking() {
        if let existing = hoverTrackingArea {
            view.removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: scrollView.frame,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        view.addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = view.convert(event.locationInWindow, from: nil)
        let inCanvas = scrollView.frame.contains(pt)
        let showLeft = inCanvas && files.count > 1 && index > 0 && pt.x < 96
        let showRight = inCanvas && files.count > 1 && index + 1 < files.count && pt.x > view.bounds.width - 96
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            prevEdgeButton.animator().alphaValue = showLeft ? 0.88 : 0.0
            nextEdgeButton.animator().alphaValue = showRight ? 0.88 : 0.0
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            prevEdgeButton.animator().alphaValue = 0.0
            nextEdgeButton.animator().alphaValue = 0.0
        }
    }

    @objc private func willToggleFullScreen() { fullScreenTransition = true }

    @objc private func didToggleFullScreen() {
        fullScreenTransition = false
        if zoomMode == .fit { applyFit() }
        view.window?.makeFirstResponder(canvas)
    }

    // MARK: Toast 提示

    private func showToast(_ text: String) {
        toastHideWork?.cancel()
        toastLabel.stringValue = text
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            toastContainer.animator().alphaValue = 0.96
        }
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                self?.toastContainer.animator().alphaValue = 0
            }
        }
        toastHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: work)
    }

    // MARK: 打开 / 导航

    func open(_ url: URL?) {
        guard let url else { return }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }

        let directory: URL
        let target: URL
        if isDirectory.boolValue {
            directory = url
            let contained = imageURLs(in: url, sortMode: sortMode)
            guard let first = contained.first else {
                files = []
                index = 0
                currentOriginal = nil
                currentInfo = nil
                canvas.image = nil
                reloadFilmstrip()
                emptyLabel.stringValue = "这个文件夹里没有图片"
                updateEmptyState()
                updateTitleAndInfo()
                return
            }
            target = first
        } else {
            directory = url.deletingLastPathComponent()
            target = url
        }

        let listed = imageURLs(in: directory, sortMode: sortMode)
        let targetPath = target.resolvingSymlinksInPath().standardizedFileURL.path
        if let match = listed.firstIndex(where: {
            $0.resolvingSymlinksInPath().standardizedFileURL.path == targetPath
        }) {
            files = listed
            index = match
        } else {
            files = [target]
            index = 0
        }
        resetTransforms()
        zoomMode = .fit
        reloadFilmstrip()
        showCurrent()
        view.window?.makeFirstResponder(canvas)
    }

    private func resetTransforms() {
        quarterTurns = 0
        flipHorizontal = false
        flipVertical = false
    }

    private func reloadFilmstrip() {
        filmstrip.setFiles(files, currentIndex: index)
        view.layoutSubtreeIfNeeded()
        filmstrip.setFrameSize(NSSize(width: filmstrip.contentWidth, height: 78))
        filmstrip.scrollToCurrent()
    }

    private func showCurrent() {
        loadGeneration &+= 1
        let gen = loadGeneration

        guard let url = currentURL else {
            currentOriginal = nil
            currentInfo = nil
            canvas.image = nil
            updateEmptyState()
            updateTitleAndInfo()
            return
        }

        filmstrip.currentIndex = index

        let presentImage: (NSImage?) -> Void = { [weak self] image in
            guard let self, self.loadGeneration == gen else { return }
            guard let image else {
                self.currentOriginal = nil
                self.currentInfo = nil
                self.canvas.image = nil
                self.emptyLabel.stringValue = "打不开 \(url.lastPathComponent)：文件已移动、已删除，或格式不支持"
                self.emptyLabel.isHidden = false
                self.updateTitleAndInfo()
                return
            }

            self.currentOriginal = image
            self.currentInfo = ImageInfoSummary.inspect(url: url, fallbackSize: image.size)
            self.applyTransformToCanvas()
            self.updateEmptyState()
            self.updateTitleAndInfo()

            var neighbours: [URL] = []
            if let next1 = self.files[safe: self.index + 1] { neighbours.append(next1) }
            if let next2 = self.files[safe: self.index + 2] { neighbours.append(next2) }
            if let prev1 = self.files[safe: self.index - 1] { neighbours.append(prev1) }
            ImageCache.shared.prefetch(neighbours)
        }

        // 缓存命中时同帧同步呈现（零闪烁），未命中时后台解码（大图不卡主线程）
        if let hit = ImageCache.shared.cached(url) {
            presentImage(hit)
        } else {
            ImageCache.shared.loadAsync(url, completion: presentImage)
        }
    }

    private func updateTitleAndInfo() {
        guard let url = currentURL else {
            view.window?.title = "掠影"
            infoOverlay.update(with: nil, zoomPercent: 100, transformHint: nil)
            return
        }

        var parts: [String] = [
            url.lastPathComponent,
            "\(index + 1) / \(files.count)"
        ]
        if let info = currentInfo {
            if !info.shortDimensions.isEmpty { parts.append(info.shortDimensions) }
            if !info.shortFileSize.isEmpty { parts.append(info.shortFileSize) }
        }
        if canvas.image != nil {
            parts.append("\(displayZoomPercent)%")
        }
        if hasUnsavedTransform { parts.append("未保存修改") }
        if isPinned { parts.append("已置顶") }
        if sortMode == .modifiedNewestFirst { parts.append("按时间") }

        view.window?.title = parts.joined(separator: "   ·   ")

        if infoVisible {
            let hint: String? = hasUnsavedTransform ? "已旋转/翻转（按 ⌘S 写回保存）" : nil
            infoOverlay.update(with: currentInfo, zoomPercent: displayZoomPercent, transformHint: hint)
        }
        onToolbarStateChanged?()
    }

    private func updateEmptyState() {
        emptyLabel.isHidden = canvas.image != nil
        if !emptyLabel.isHidden, emptyLabel.stringValue.isEmpty || !files.isEmpty {
            emptyLabel.stringValue = "把图片拖到这里，或按 ⌘O 打开"
        }
    }

    @objc private func showNextImageAction() { showNextImage() }
    @objc private func showPreviousImageAction() { showPreviousImage() }

    func showNextImage() {
        guard index + 1 < files.count else {
            NSSound.beep()
            return
        }
        go(to: index + 1)
    }

    func showPreviousImage() {
        guard index > 0 else {
            NSSound.beep()
            return
        }
        go(to: index - 1)
    }

    private func go(to newIndex: Int) {
        guard files.indices.contains(newIndex), newIndex != index else { return }
        index = newIndex
        resetTransforms()
        zoomMode = .fit
        showCurrent()
    }

    @objc func goFirstImage() {
        guard !files.isEmpty else { return }
        go(to: 0)
    }

    @objc func goLastImage() {
        guard !files.isEmpty else { return }
        go(to: files.count - 1)
    }

    // MARK: 旋转、翻转与写回保存 (⌘S)

    private func applyTransformToCanvas() {
        guard let original = currentOriginal else { return }
        let sizeBefore = canvas.image?.size

        let displayed: NSImage
        if !hasUnsavedTransform {
            displayed = original
        } else if let transformed = renderTransformedImage(original) {
            displayed = transformed
        } else {
            displayed = original
        }

        canvas.image = displayed
        canvas.animates = !hasUnsavedTransform && (currentURL?.pathExtension.lowercased() == "gif")
        canvas.setFrameSize(NSSize(width: max(displayed.size.width, 1), height: max(displayed.size.height, 1)))

        if zoomMode == .fit || sizeBefore != displayed.size {
            applyFit()
        } else {
            recenter()
        }
        updateTitleAndInfo()
    }

    private func renderTransformedImage(_ image: NSImage) -> NSImage? {
        guard let cg = renderTransformedCGImage(image) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private func renderTransformedCGImage(_ image: NSImage) -> CGImage? {
        var rect = NSRect(origin: .zero, size: image.size)
        guard let sourceCG = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let w = sourceCG.width
        let h = sourceCG.height
        guard w > 0, h > 0 else { return nil }

        let turns = ((quarterTurns % 4) + 4) % 4
        let swap = turns % 2 != 0
        let outW = swap ? h : w
        let outH = swap ? w : h

        let colorSpace = sourceCG.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .high
        ctx.translateBy(x: CGFloat(outW) / 2, y: CGFloat(outH) / 2)
        if flipHorizontal { ctx.scaleBy(x: -1, y: 1) }
        if flipVertical { ctx.scaleBy(x: 1, y: -1) }
        ctx.rotate(by: -CGFloat(turns) * .pi / 2)
        ctx.draw(sourceCG, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage()
    }

    @objc func rotateRight() {
        guard currentOriginal != nil else { return }
        quarterTurns = (quarterTurns + 1) % 4
        applyTransformToCanvas()
    }

    @objc func rotateLeft() {
        guard currentOriginal != nil else { return }
        quarterTurns = (quarterTurns + 3) % 4
        applyTransformToCanvas()
    }

    @objc func flipHorizontalAction() {
        guard currentOriginal != nil else { return }
        flipHorizontal.toggle()
        applyTransformToCanvas()
    }

    @objc func flipVerticalAction() {
        guard currentOriginal != nil else { return }
        flipVertical.toggle()
        applyTransformToCanvas()
    }

    @objc func saveTransformedImage() {
        guard let url = currentURL, let original = currentOriginal else { return }
        guard hasUnsavedTransform else {
            showToast("当前图片没有旋转或翻转修改")
            return
        }
        let ext = url.pathExtension.lowercased()
        if kReadOnlyFormats.contains(ext) {
            showToast(".\(ext) 格式不支持直接写回保存")
            NSSound.beep()
            return
        }
        guard let cgImage = renderTransformedCGImage(original) else {
            showToast("保存失败：无法生成图像")
            NSSound.beep()
            return
        }

        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        let utType = source.flatMap { CGImageSourceGetType($0) }
            ?? (UTType(filenameExtension: ext)?.identifier as CFString?)
            ?? (UTType.png.identifier as CFString)

        var metadata: [CFString: Any] = [:]
        if let source, let existing = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            metadata = existing
        }
        // 像素已经旋正，重置 EXIF 方向为 1，防止二次旋转
        metadata[kCGImagePropertyOrientation] = 1
        if var tiff = metadata[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            metadata[kCGImagePropertyTIFFDictionary] = tiff
        }
        if ext == "jpg" || ext == "jpeg" || ext == "heic" || ext == "heif" {
            metadata[kCGImageDestinationLossyCompressionQuality] = 0.94
        }

        let tmpURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).lueying-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        guard let dest = CGImageDestinationCreateWithURL(tmpURL as CFURL, utType, 1, nil) else {
            showToast("不支持写回此图片格式")
            NSSound.beep()
            return
        }
        CGImageDestinationAddImage(dest, cgImage, metadata as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            showToast("写入图片失败")
            NSSound.beep()
            return
        }

        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmpURL)
            ImageCache.shared.forget(url)
            filmstrip.invalidateThumbnail(for: url)
            resetTransforms()
            showCurrent()
            showToast("已保存修改")
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
            NSSound.beep()
        }
    }

    // MARK: 缩放（修正 Retina 1:1 物理像素 & 双击往返切换 Bug）

    private func applyFit() {
        guard let image = canvas.image else { return }
        let clipView = scrollView.contentView
        let available = clipView.frame.size
        guard image.size.width > 0, image.size.height > 0, available.width > 8, available.height > 8 else { return }

        var fit = min(available.width / image.size.width, available.height / image.size.height)
        fit = min(fit, oneToOneMagnification)
        fit = max(fit, 0.02)

        adjustingMagnification = true
        scrollView.minMagnification = max(fit * 0.4, 0.02)
        scrollView.maxMagnification = 12
        scrollView.setMagnification(fit, centeredAt: NSPoint(x: canvas.frame.midX, y: canvas.frame.midY))
        adjustingMagnification = false
        scrollView.magnification = min(max(fit, scrollView.minMagnification), scrollView.maxMagnification)
        recenter()
        zoomMode = .fit
        updateTitleAndInfo()
    }

    private func setActualSize(centeredAt point: NSPoint) {
        let target = oneToOneMagnification
        adjustingMagnification = true
        scrollView.setMagnification(target, centeredAt: point)
        adjustingMagnification = false
        scrollView.magnification = target
        recenter()
        zoomMode = .actual
        updateTitleAndInfo()
    }

    @objc func actualSize() {
        setActualSize(centeredAt: NSPoint(x: canvas.frame.midX, y: canvas.frame.midY))
    }

    @objc func fitToWindow() {
        applyFit()
    }

    @objc func zoomIn() { zoom(by: 1.25, at: NSPoint(x: canvas.frame.midX, y: canvas.frame.midY)) }
    @objc func zoomOut() { zoom(by: 1 / 1.25, at: NSPoint(x: canvas.frame.midX, y: canvas.frame.midY)) }

    private func zoom(by factor: CGFloat, at point: NSPoint) {
        guard canvas.image != nil else { return }
        adjustingMagnification = true
        let current = scrollView.magnification
        let target = min(max(current * factor, scrollView.minMagnification), scrollView.maxMagnification)
        scrollView.setMagnification(target, centeredAt: point)
        adjustingMagnification = false
        zoomMode = .custom
        updateTitleAndInfo()
    }

    func toggleZoomAtCenter() {
        toggleZoom(at: NSPoint(x: canvas.frame.midX, y: canvas.frame.midY))
    }

    private func toggleZoom(at point: NSPoint) {
        guard let image = canvas.image else { return }
        let available = scrollView.contentView.frame.size
        let fitScale = min(min(available.width / max(image.size.width, 1), available.height / max(image.size.height, 1)), oneToOneMagnification)

        // 若图片本身小于窗口（适应窗口已经是 100%），双击在 100% 与 200% 间切换
        if abs(fitScale - oneToOneMagnification) < 0.01 {
            if zoomMode == .fit {
                zoom(by: 2.0, at: point)
            } else {
                applyFit()
            }
            return
        }

        if zoomMode == .actual || abs(scrollView.magnification - oneToOneMagnification) < 0.01 {
            applyFit()
        } else {
            setActualSize(centeredAt: point)
        }
    }

    private func recenter() {
        let clipView = scrollView.contentView
        let constrained = clipView.constrainBoundsRect(clipView.bounds)
        clipView.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    // MARK: 复制、删除、撤销删除 (⌘Z)、外部打开

    @objc func copyCurrentImage() {
        guard let displayed = canvas.image else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        var wrote = false
        if let tiff = displayed.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            pb.setData(png, forType: .png)
            pb.setData(tiff, forType: .tiff)
            wrote = true
        }
        if !wrote {
            pb.writeObjects([displayed])
        }
        showToast("已复制图片")
    }

    @objc func copyCurrentPath() {
        guard let url = currentURL else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(url.path, forType: .string)
        showToast("已复制文件路径")
    }

    @objc func moveCurrentToTrash() {
        guard let url = currentURL else { return }
        var trashURL: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &trashURL)
        } catch {
            showToast("移到废纸篓失败：\(error.localizedDescription)")
            NSSound.beep()
            return
        }

        if let trashed = trashURL as URL? {
            undoTrashStack.append(TrashedRecord(originalURL: url, trashURL: trashed, originalIndex: index))
            if undoTrashStack.count > 30 { undoTrashStack.removeFirst() }
        }

        ImageCache.shared.forget(url)
        files.remove(at: index)
        if files.isEmpty {
            index = 0
            currentOriginal = nil
            currentInfo = nil
            canvas.image = nil
            reloadFilmstrip()
            updateEmptyState()
            updateTitleAndInfo()
            showToast("已移到废纸篓（按 ⌘Z 可撤销）")
            return
        }
        if index >= files.count { index = files.count - 1 }
        resetTransforms()
        reloadFilmstrip()
        showCurrent()
        showToast("已移到废纸篓（按 ⌘Z 可撤销）")
    }

    @objc func undoLastTrash() {
        guard let record = undoTrashStack.popLast() else {
            NSSound.beep()
            return
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: record.trashURL.path) else {
            showToast("废纸篓里已找不到该文件")
            NSSound.beep()
            return
        }

        var restoreTarget = record.originalURL
        if fm.fileExists(atPath: restoreTarget.path) {
            let ext = restoreTarget.pathExtension
            let stem = restoreTarget.deletingPathExtension().lastPathComponent
            let dir = restoreTarget.deletingLastPathComponent()
            var n = 2
            while fm.fileExists(atPath: restoreTarget.path) {
                let name = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
                restoreTarget = dir.appendingPathComponent(name)
                n += 1
            }
        }

        do {
            try fm.moveItem(at: record.trashURL, to: restoreTarget)
            let insertAt = min(max(0, record.originalIndex), files.count)
            files.insert(restoreTarget, at: insertAt)
            index = insertAt
            resetTransforms()
            zoomMode = .fit
            reloadFilmstrip()
            showCurrent()
            showToast("已撤销删除：\(restoreTarget.lastPathComponent)")
        } catch {
            showToast("撤销删除失败：\(error.localizedDescription)")
            NSSound.beep()
        }
    }

    @objc func revealInFinder() {
        guard let url = currentURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func revealInZheYe() {
        guard let url = currentURL else { return }
        guard let zheyeApp = Self.zheYeAppURL() else {
            revealInFinder()
            return
        }
        var components = URLComponents()
        components.scheme = "tabexplorer"
        components.host = "reveal"
        components.queryItems = [URLQueryItem(name: "path", value: url.path)]
        let targetURL = components.url ?? url
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([targetURL], withApplicationAt: zheyeApp, configuration: config) { [weak self] _, error in
            if error != nil {
                DispatchQueue.main.async {
                    self?.revealInFinder()
                }
            }
        }
    }

    static func zheYeAppURL() -> URL? {
        let preferred = URL(fileURLWithPath: "/Applications/折页.app")
        if FileManager.default.fileExists(atPath: preferred.path) {
            return preferred
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.sheva.tabexplorer")
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image, .folder]
        panel.prompt = "打开"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    // MARK: 显示选项开关

    @objc func toggleFilmstrip() {
        filmstripVisible.toggle()
        if zoomMode == .fit { applyFit() }
        onToolbarStateChanged?()
    }

    @objc func toggleCheckerboard() {
        canvas.showCheckerboard.toggle()
        showToast(canvas.showCheckerboard ? "已开启透明棋盘格背景" : "已关闭透明棋盘格背景")
        onToolbarStateChanged?()
    }

    @objc func togglePinWindow() {
        isPinned.toggle()
        view.window?.level = isPinned ? .floating : .normal
        updateTitleAndInfo()
        showToast(isPinned ? "已置顶窗口" : "已取消置顶")
    }

    @objc func toggleInfoOverlay() {
        infoVisible.toggle()
        infoOverlay.isHidden = !infoVisible
        if infoVisible {
            let hint: String? = hasUnsavedTransform ? "已旋转/翻转（按 ⌘S 写回保存）" : nil
            infoOverlay.update(with: currentInfo, zoomPercent: displayZoomPercent, transformHint: hint)
        }
        onToolbarStateChanged?()
    }

    @objc func toggleSortMode() {
        setSortMode(sortMode.toggled)
    }

    func setSortMode(_ mode: SortMode) {
        guard mode != sortMode else { return }
        sortMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "LueYingSortMode")
        if let cur = currentURL {
            let dir = cur.deletingLastPathComponent()
            let curPath = cur.resolvingSymlinksInPath().standardizedFileURL.path
            files = imageURLs(in: dir, sortMode: sortMode)
            index = files.firstIndex(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == curPath }) ?? 0
            reloadFilmstrip()
        }
        updateTitleAndInfo()
        showToast("排序：\(sortMode.label)")
    }

    @objc func toggleFullScreen(_ sender: Any?) {
        view.window?.toggleFullScreen(sender)
    }

    // MARK: 右键菜单

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        let hasImage = currentURL != nil

        addMenuItem(menu, "复制图片 (⌘C)", action: #selector(copyCurrentImage), enabled: hasImage)
        addMenuItem(menu, "复制文件路径 (⌥⌘C)", action: #selector(copyCurrentPath), enabled: hasImage)
        menu.addItem(.separator())

        addMenuItem(menu, "适应窗口 (⌘0)", action: #selector(fitToWindow), enabled: hasImage)
        addMenuItem(menu, "1:1 实际大小 (⌘1)", action: #selector(actualSize), enabled: hasImage)
        menu.addItem(.separator())

        addMenuItem(menu, "向右旋转 (R)", action: #selector(rotateRight), enabled: hasImage)
        addMenuItem(menu, "向左旋转 (⇧R)", action: #selector(rotateLeft), enabled: hasImage)
        addMenuItem(menu, "水平翻转 (H)", action: #selector(flipHorizontalAction), enabled: hasImage)
        addMenuItem(menu, "垂直翻转 (V)", action: #selector(flipVerticalAction), enabled: hasImage)
        if hasUnsavedTransform {
            addMenuItem(menu, "保存旋转/翻转 (⌘S)", action: #selector(saveTransformedImage), enabled: true)
        }
        menu.addItem(.separator())

        let checker = addMenuItem(menu, "透明棋盘格背景 (B)", action: #selector(toggleCheckerboard), enabled: true)
        checker.state = canvas.showCheckerboard ? .on : .off
        let pin = addMenuItem(menu, "窗口置顶 (P)", action: #selector(togglePinWindow), enabled: true)
        pin.state = isPinned ? .on : .off
        let info = addMenuItem(menu, "照片信息 / EXIF (I)", action: #selector(toggleInfoOverlay), enabled: hasImage)
        info.state = infoVisible ? .on : .off

        let sortSub = NSMenu()
        let byName = NSMenuItem(title: SortMode.name.label, action: #selector(selectSortByName), keyEquivalent: "")
        byName.target = self
        byName.state = sortMode == .name ? .on : .off
        sortSub.addItem(byName)
        let byDate = NSMenuItem(title: SortMode.modifiedNewestFirst.label, action: #selector(selectSortByDate), keyEquivalent: "")
        byDate.target = self
        byDate.state = sortMode == .modifiedNewestFirst ? .on : .off
        sortSub.addItem(byDate)
        let sortRoot = NSMenuItem(title: "排序方式 (S)", action: nil, keyEquivalent: "")
        sortRoot.submenu = sortSub
        menu.addItem(sortRoot)
        menu.addItem(.separator())

        if ViewerViewController.zheYeAppURL() != nil {
            addMenuItem(menu, "在折页中显示", action: #selector(revealInZheYe), enabled: hasImage)
        }
        addMenuItem(menu, "在访达中显示 (⌘⌥R)", action: #selector(revealInFinder), enabled: hasImage)
        menu.addItem(.separator())

        addMenuItem(menu, "移到废纸篓 (Delete)", action: #selector(moveCurrentToTrash), enabled: hasImage)
        if canUndoTrash {
            addMenuItem(menu, "撤销删除 (⌘Z)", action: #selector(undoLastTrash), enabled: true)
        }
        return menu
    }

    @discardableResult
    private func addMenuItem(_ menu: NSMenu, _ title: String, action: Selector, enabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    @objc private func selectSortByName() { setSortMode(.name) }
    @objc private func selectSortByDate() { setSortMode(.modifiedNewestFirst) }

    // MARK: 键盘

    func focusCanvas() {
        view.window?.makeFirstResponder(canvas)
    }

    override func keyDown(with event: NSEvent) {
        if handleKey(event) { return }
        super.keyDown(with: event)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        // 仅保留真正的组合修饰键：macOS 硬件方向键/翻页键/Fn+Delete 自带 .numericPad 与 .function，
        // 不能用 .deviceIndependentFlagsMask 做 flags.isEmpty 判断，否则真实键盘方向键会被全部忽略。
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if flags == .command {
            if let ch = event.charactersIgnoringModifiers {
                if ch == "=" || ch == "+" { zoomIn(); return true }
                if ch == "-" { zoomOut(); return true }
            }
        }

        switch event.keyCode {
        case 123, 126, 116: // ← ↑ PageUp
            if flags.isEmpty { showPreviousImage(); return true }
        case 124, 125, 121: // → ↓ PageDown
            if flags.isEmpty { showNextImage(); return true }
        case 115: // Home
            goFirstImage(); return true
        case 119: // End
            goLastImage(); return true
        case 51, 117: // Delete / Forward Delete
            if flags.isEmpty || flags == .command {
                moveCurrentToTrash()
                return true
            }
        case 53: // Esc
            if view.window?.styleMask.contains(.fullScreen) == true {
                view.window?.toggleFullScreen(nil)
            } else {
                view.window?.performClose(nil)
            }
            return true
        case 103: // F11
            toggleFullScreen(nil)
            return true
        default:
            break
        }

        if flags == [.shift], event.charactersIgnoringModifiers?.lowercased() == "r" {
            rotateLeft()
            return true
        }

        if flags.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased() {
            switch ch {
            case "f": toggleFullScreen(nil); return true
            case "r": rotateRight(); return true
            case "h": flipHorizontalAction(); return true
            case "v": flipVerticalAction(); return true
            case "b": toggleCheckerboard(); return true
            case "p": togglePinWindow(); return true
            case "i": toggleInfoOverlay(); return true
            case "s": toggleSortMode(); return true
            case "=", "+": zoomIn(); return true
            case "-": zoomOut(); return true
            default: break
            }
        }
        return false
    }
}

// MARK: - 窗口与精简工具栏

final class ViewerWindow: NSWindow {
    var onKeyDown: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }
}

final class ViewerWindowController: NSWindowController, NSWindowDelegate {
    private let viewer = ViewerViewController()
    private var pinToolbarItem: NSToolbarItem?
    private var infoToolbarItem: NSToolbarItem?
    private var checkerToolbarItem: NSToolbarItem?

    init() {
        let window = ViewerWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "掠影"
        window.minSize = NSSize(width: 440, height: 320)
        window.toolbarStyle = .unifiedCompact
        window.backgroundColor = Theme.canvas
        super.init(window: window)
        window.contentViewController = viewer
        window.onKeyDown = { [weak viewer] event in
            viewer?.handleKey(event) ?? false
        }
        window.center()
        window.setFrameAutosaveName("LueYingMainWindow")
        window.delegate = self

        let toolbar = NSToolbar(identifier: "LueYingToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        viewer.onToolbarStateChanged = { [weak self] in
            self?.refreshToolbarIcons()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func open(_ url: URL) {
        guard let window else { return }
        if !window.isVisible { showWindow(nil) }
        viewer.open(url)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        viewer.focusCanvas()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        viewer.focusCanvas()
    }

    var viewController: ViewerViewController { viewer }

    private func refreshToolbarIcons() {
        pinToolbarItem?.image = NSImage(
            systemSymbolName: viewer.isPinned ? "pin.fill" : "pin",
            accessibilityDescription: "窗口置顶"
        )
        infoToolbarItem?.image = NSImage(
            systemSymbolName: viewer.infoVisible ? "info.circle.fill" : "info.circle",
            accessibilityDescription: "照片信息"
        )
        checkerToolbarItem?.image = NSImage(
            systemSymbolName: viewer.showCheckerboard ? "checkerboard.rectangle" : "square.dashed",
            accessibilityDescription: "透明棋盘格"
        )
    }
}

extension ViewerWindowController: NSToolbarDelegate {
    private enum Item {
        static let fit = NSToolbarItem.Identifier("fit")
        static let actual = NSToolbarItem.Identifier("actual")
        static let rotateLeft = NSToolbarItem.Identifier("rotateLeft")
        static let rotateRight = NSToolbarItem.Identifier("rotateRight")
        static let checker = NSToolbarItem.Identifier("checker")
        static let filmstrip = NSToolbarItem.Identifier("filmstrip")
        static let info = NSToolbarItem.Identifier("info")
        static let pin = NSToolbarItem.Identifier("pin")
        static let trash = NSToolbarItem.Identifier("trash")
        static let fullscreen = NSToolbarItem.Identifier("fullscreen")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            Item.fit, Item.actual,
            .flexibleSpace,
            Item.rotateLeft, Item.rotateRight, Item.checker, Item.filmstrip,
            .flexibleSpace,
            Item.info, Item.pin, Item.trash, Item.fullscreen
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.isBordered = true
        item.target = viewController

        switch itemIdentifier {
        case Item.fit:
            item.label = "适应窗口"
            item.toolTip = "适应窗口 (⌘0)"
            item.image = NSImage(systemSymbolName: "arrow.down.right.and.arrow.up.left", accessibilityDescription: "适应窗口")
            item.action = #selector(ViewerViewController.fitToWindow)
        case Item.actual:
            item.label = "1:1 实际大小"
            item.toolTip = "1:1 物理像素大小 (⌘1)"
            item.image = NSImage(systemSymbolName: "1.magnifyingglass", accessibilityDescription: "实际大小")
            item.action = #selector(ViewerViewController.actualSize)
        case Item.rotateLeft:
            item.label = "左转"
            item.toolTip = "向左旋转 (⇧R)"
            item.image = NSImage(systemSymbolName: "rotate.left", accessibilityDescription: "向左旋转")
            item.action = #selector(ViewerViewController.rotateLeft)
        case Item.rotateRight:
            item.label = "右转"
            item.toolTip = "向右旋转 (R)"
            item.image = NSImage(systemSymbolName: "rotate.right", accessibilityDescription: "向右旋转")
            item.action = #selector(ViewerViewController.rotateRight)
        case Item.checker:
            item.label = "透明背景"
            item.toolTip = "透明棋盘格背景 (B)"
            item.image = NSImage(systemSymbolName: "square.dashed", accessibilityDescription: "透明棋盘格")
            item.action = #selector(ViewerViewController.toggleCheckerboard)
            checkerToolbarItem = item
        case Item.filmstrip:
            item.label = "缩略图"
            item.toolTip = "显示/隐藏底部缩略图 (⌘T)"
            item.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "缩略图")
            item.action = #selector(ViewerViewController.toggleFilmstrip)
        case Item.info:
            item.label = "照片信息"
            item.toolTip = "照片信息 / EXIF (I)"
            item.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: "照片信息")
            item.action = #selector(ViewerViewController.toggleInfoOverlay)
            infoToolbarItem = item
        case Item.pin:
            item.label = "置顶"
            item.toolTip = "窗口置顶 (P)"
            item.image = NSImage(systemSymbolName: "pin", accessibilityDescription: "窗口置顶")
            item.action = #selector(ViewerViewController.togglePinWindow)
            pinToolbarItem = item
        case Item.trash:
            item.label = "删除"
            item.toolTip = "移到废纸篓 (Delete，⌘Z 可撤销)"
            item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "移到废纸篓")
            item.action = #selector(ViewerViewController.moveCurrentToTrash)
        case Item.fullscreen:
            item.label = "全屏"
            item.toolTip = "全屏 (F)"
            item.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: "全屏")
            item.action = #selector(ViewerViewController.toggleFullScreen(_:))
        default:
            return nil
        }
        return item
    }
}

// MARK: - AppDelegate & 自动化自检

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: ViewerWindowController?
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMainMenu()

        let windowController = ViewerWindowController()
        controller = windowController
        windowController.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)

        var toOpen = pendingURLs
        pendingURLs = []
        if toOpen.isEmpty {
            for argument in CommandLine.arguments.dropFirst() where !argument.hasPrefix("-") {
                let url = URL(fileURLWithPath: (argument as NSString).expandingTildeInPath)
                if FileManager.default.fileExists(atPath: url.path) { toOpen.append(url) }
            }
        }
        if let first = toOpen.first { windowController.open(first) }
        runSelfTestIfRequested(windowController)
    }

    private func runSelfTestIfRequested(_ windowController: ViewerWindowController) {
        guard let script = ProcessInfo.processInfo.environment["KUAITU_SELFTEST"], !script.isEmpty else { return }
        let hold = ProcessInfo.processInfo.environment["KUAITU_SELFTEST_HOLD"] == "1"
        windowController.window?.makeKey()
        var delay = 0.7
        for step in script.split(separator: ",").map(String.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                self.performSelfTestStep(step, window: windowController.window)
            }
            delay += 0.35
        }
        if !hold {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.5) {
                let window = windowController.window
                let v = windowController.viewController
                self.log("done, title = \(window?.title ?? "?"), files = \(v.fileCount), zoom = \(v.displayZoomPercent)%, pinned = \(v.isPinned), info = \(v.infoVisible), checker = \(v.showCheckerboard)")
                NSApp.terminate(nil)
            }
        }
    }

    private func performSelfTestStep(_ step: String, window: NSWindow?) {
        guard let viewer = controller?.viewController else { return }

        switch step {
        case "zin":
            viewer.zoomIn()
            log("zin -> zoom=\(viewer.displayZoomPercent)%")
            return
        case "zout":
            viewer.zoomOut()
            log("zout -> zoom=\(viewer.displayZoomPercent)%")
            return
        case "fit":
            viewer.fitToWindow()
            log("fit -> zoom=\(viewer.displayZoomPercent)%")
            return
        case "actual":
            viewer.actualSize()
            log("actual -> zoom=\(viewer.displayZoomPercent)%")
            return
        case "dblzoom":
            let before = viewer.displayZoomPercent
            viewer.toggleZoomAtCenter()
            let mid = viewer.displayZoomPercent
            viewer.toggleZoomAtCenter()
            let after = viewer.displayZoomPercent
            log("dblzoom -> \(before)% -> \(mid)% -> \(after)%")
            return
        case "undo":
            viewer.undoLastTrash()
            log("undo -> files=\(viewer.fileCount), title=\(window?.title ?? "?")")
            return
        case "fliph":
            viewer.flipHorizontalAction()
            log("fliph -> unsaved=\(viewer.hasUnsavedTransform)")
            return
        case "info":
            viewer.toggleInfoOverlay()
            log("info -> visible=\(viewer.infoVisible)")
            return
        case "checker":
            viewer.toggleCheckerboard()
            log("checker -> \(viewer.showCheckerboard)")
            return
        case "pin":
            viewer.togglePinWindow()
            log("pin -> \(viewer.isPinned)")
            return
        case "copy":
            viewer.copyCurrentImage()
            log("copy -> pbHasPNG=\(NSPasteboard.general.data(forType: .png) != nil)")
            return
        case "fs":
            window?.toggleFullScreen(nil)
            log("fs requested")
            return
        default:
            break
        }

        // 模拟真实 macOS 硬件键盘事件（方向键会附带 .numericPad 与 .function 标志）
        let arrowFlags: NSEvent.ModifierFlags = [.numericPad, .function]
        let codes: [String: (UInt16, String, NSEvent.ModifierFlags)] = [
            "next": (125, "\u{F701}", arrowFlags),
            "prev": (126, "\u{F700}", arrowFlags),
            "right": (124, "\u{F703}", arrowFlags),
            "left": (123, "\u{F702}", arrowFlags),
            "del": (51, "\u{8}", []),
            "rot": (15, "r", []),
            "esc": (53, "\u{1B}", [])
        ]
        guard let (code, characters, modFlags) = codes[step] else { return }
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: code
        ) else { return }
        NSApp.sendEvent(event)
        log("\(step) -> \(window?.title ?? "?")")
    }

    private func log(_ message: String) {
        FileHandle.standardError.write("[selftest] \(message)\n".data(using: .utf8)!)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        if let controller {
            controller.open(first)
        } else {
            pendingURLs = urls
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = controller?.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

// MARK: - 菜单栏

private func buildMainMenu() -> NSMenu {
    let mainMenu = NSMenu()

    // 应用菜单
    let appMenuItem = NSMenuItem()
    mainMenu.addItem(appMenuItem)
    let appMenu = NSMenu(title: "掠影")
    appMenu.addItem(withTitle: "关于 掠影", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    let hideItem = appMenu.addItem(withTitle: "隐藏 掠影", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    hideItem.target = NSApp
    let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    hideOthers.keyEquivalentModifierMask = [.command, .option]
    hideOthers.target = NSApp
    appMenu.addItem(.separator())
    let quitItem = appMenu.addItem(withTitle: "退出 掠影", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    quitItem.target = NSApp
    appMenuItem.submenu = appMenu

    // 文件
    let fileMenuItem = NSMenuItem()
    mainMenu.addItem(fileMenuItem)
    let fileMenu = NSMenu(title: "文件")
    fileMenu.addItem(withTitle: "打开…", action: #selector(ViewerViewController.openDocument(_:)), keyEquivalent: "o")
    fileMenu.addItem(withTitle: "保存旋转/翻转修改", action: #selector(ViewerViewController.saveTransformedImage), keyEquivalent: "s")
    fileMenu.addItem(.separator())
    if ViewerViewController.zheYeAppURL() != nil {
        fileMenu.addItem(withTitle: "在折页中显示", action: #selector(ViewerViewController.revealInZheYe), keyEquivalent: "")
    }
    let revealFinder = fileMenu.addItem(withTitle: "在访达中显示", action: #selector(ViewerViewController.revealInFinder), keyEquivalent: "r")
    revealFinder.keyEquivalentModifierMask = [.command, .option]
    fileMenu.addItem(.separator())
    let trashItem = fileMenu.addItem(withTitle: "移到废纸篓", action: #selector(ViewerViewController.moveCurrentToTrash), keyEquivalent: "\u{8}")
    trashItem.keyEquivalentModifierMask = []
    fileMenu.addItem(.separator())
    let closeItem = fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    closeItem.target = nil
    fileMenuItem.submenu = fileMenu

    // 编辑
    let editMenuItem = NSMenuItem()
    mainMenu.addItem(editMenuItem)
    let editMenu = NSMenu(title: "编辑")
    editMenu.addItem(withTitle: "撤销删除", action: #selector(ViewerViewController.undoLastTrash), keyEquivalent: "z")
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "复制图片", action: #selector(ViewerViewController.copyCurrentImage), keyEquivalent: "c")
    let copyPathItem = editMenu.addItem(withTitle: "复制文件路径", action: #selector(ViewerViewController.copyCurrentPath), keyEquivalent: "c")
    copyPathItem.keyEquivalentModifierMask = [.command, .option]
    editMenuItem.submenu = editMenu

    // 显示
    let viewMenuItem = NSMenuItem()
    mainMenu.addItem(viewMenuItem)
    let viewMenu = NSMenu(title: "显示")
    viewMenu.addItem(withTitle: "第一张", action: #selector(ViewerViewController.goFirstImage), keyEquivalent: "\u{F700}")
    viewMenu.addItem(withTitle: "最后一张", action: #selector(ViewerViewController.goLastImage), keyEquivalent: "\u{F701}")
    viewMenu.addItem(withTitle: "切换排序方式（文件名 / 修改时间）", action: #selector(ViewerViewController.toggleSortMode), keyEquivalent: "")
    viewMenu.addItem(.separator())
    viewMenu.addItem(withTitle: "适应窗口", action: #selector(ViewerViewController.fitToWindow), keyEquivalent: "0")
    viewMenu.addItem(withTitle: "1:1 实际大小", action: #selector(ViewerViewController.actualSize), keyEquivalent: "1")
    viewMenu.addItem(withTitle: "放大", action: #selector(ViewerViewController.zoomIn), keyEquivalent: "=")
    viewMenu.addItem(withTitle: "缩小", action: #selector(ViewerViewController.zoomOut), keyEquivalent: "-")
    viewMenu.addItem(.separator())
    viewMenu.addItem(withTitle: "向右旋转", action: #selector(ViewerViewController.rotateRight), keyEquivalent: "r")
    let rotateLeftItem = viewMenu.addItem(withTitle: "向左旋转", action: #selector(ViewerViewController.rotateLeft), keyEquivalent: "r")
    rotateLeftItem.keyEquivalentModifierMask = [.command, .shift]
    viewMenu.addItem(withTitle: "水平翻转", action: #selector(ViewerViewController.flipHorizontalAction), keyEquivalent: "")
    viewMenu.addItem(withTitle: "垂直翻转", action: #selector(ViewerViewController.flipVerticalAction), keyEquivalent: "")
    viewMenu.addItem(.separator())
    viewMenu.addItem(withTitle: "透明棋盘格背景", action: #selector(ViewerViewController.toggleCheckerboard), keyEquivalent: "")
    viewMenu.addItem(withTitle: "照片信息 / EXIF", action: #selector(ViewerViewController.toggleInfoOverlay), keyEquivalent: "i")
    viewMenu.addItem(withTitle: "窗口置顶", action: #selector(ViewerViewController.togglePinWindow), keyEquivalent: "")
    viewMenu.addItem(withTitle: "显示/隐藏缩略图", action: #selector(ViewerViewController.toggleFilmstrip), keyEquivalent: "t")
    viewMenu.addItem(withTitle: "进入全屏幕", action: #selector(ViewerViewController.toggleFullScreen(_:)), keyEquivalent: "f")
    viewMenuItem.submenu = viewMenu

    // 窗口
    let windowMenuItem = NSMenuItem()
    mainMenu.addItem(windowMenuItem)
    let windowMenu = NSMenu(title: "窗口")
    windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    windowMenuItem.submenu = windowMenu
    NSApp.windowsMenu = windowMenu

    return mainMenu
}

// MARK: - 启动

let application = NSApplication.shared
application.setActivationPolicy(.regular)
let delegate = AppDelegate()
application.delegate = delegate
application.run()
