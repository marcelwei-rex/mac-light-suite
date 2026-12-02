import Foundation
import Darwin
import CoreServices
import ScannerKit
import IndexKit
import QueryKit

/// 把扫描器的回调接到 IndexStore 上。
final class StoreSink: ScanSink {
    private let store: IndexStore
    private let generation: UInt64
    private let lock = NSLock()
    private(set) var inserted = 0

    var currentCount: Int {
        lock.lock(); defer { lock.unlock() }
        return inserted
    }

    init(store: IndexStore, generation: UInt64) {
        self.store = store
        self.generation = generation
    }

    func beginDirectory(
        parentID: UInt64,
        name: String,
        fileID: UInt64,
        volumeSeq: UInt8,
        path: String
    ) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        do {
            return try store.beginDirectory(
                parentID: parentID,
                name: name,
                fileID: fileID,
                volumeSeq: volumeSeq,
                path: path,
                generation: generation
            )
        } catch {
            return parentID
        }
    }

    func addEntries(_ entries: [ScannedEntry], parentID: UInt64) {
        lock.lock(); defer { lock.unlock() }
        do {
            try store.addEntries(entries, parentID: parentID, generation: generation)
            inserted += entries.count
        } catch {
            // 单批失败不中断整次扫描；下一轮代次扫描会补齐。
        }
    }

    func endDirectory(_ id: UInt64, generation: UInt64, complete: Bool) {
        lock.lock(); defer { lock.unlock() }
        try? store.endDirectory(id, generation: generation, complete: complete)
    }
}

public enum EngineStatus: Sendable, Equatable {
    case starting
    case scanning(discovered: Int)
    case ready
    case failed(String)
}

public struct RootSpec: Sendable {
    public var path: String
    public var priority: Int
    public var volumeSeq: UInt8

    public init(path: String, priority: Int, volumeSeq: UInt8) {
        self.path = path
        self.priority = priority
        self.volumeSeq = volumeSeq
    }
}

public final class Engine: @unchecked Sendable {
    private let store: IndexStore
    private let roots: [RootSpec]
    private var query: QueryEngine
    private let statusLock = NSLock()
    private var _status: EngineStatus = .starting
    private var scanned = 0
    private var generation: UInt64 = 1
    private var activeSink: StoreSink?
    private var watchers: [FSWatcher] = []
    private var rootAnchors: [(path: String, id: UInt64, volumeSeq: UInt8)] = []
    private var dirtyPaths: Set<String> = []
    private var dirtyDirs: Set<String> = []
    private let dirtyLock = NSLock()
    private var flushScheduled = false
    private let flushQueue = DispatchQueue(label: "com.sheva.findfast.flush")
    private var cachedCount = 0
    private var startedOnce = false
    private var isScanning = false
    private var lastCompaction = Date.distantPast
    private var lastPersist = Date.distantPast
    private var latestEventID: UInt64 = 0
    private var persistedEventID: UInt64 = 0
    private var needsFullScan = false
    private var resumed = false
    private let scanQueue = DispatchQueue(label: "com.sheva.findfast.scan", qos: .utility)
    private let startLock = NSLock()
    private var stopped = false
    private var activeScanner: TreeScanner?
    public private(set) var startedFromCache = false

    private var isStopped: Bool {
        startLock.lock(); defer { startLock.unlock() }
        return stopped
    }

    private var snapshotURL: URL {
        URL(fileURLWithPath: store.path).deletingLastPathComponent().appendingPathComponent("snapshot.bin")
    }

    public init(store: IndexStore, roots: [RootSpec]) {
        self.store = store
        self.roots = roots
        self.query = QueryEngine(store: store, roots: [:])
    }

    public var status: EngineStatus {
        statusLock.lock(); defer { statusLock.unlock() }
        return _status
    }

    public var indexedCount: Int {
        max(cachedCount, activeSink?.currentCount ?? 0)
    }

    public func search(_ raw: String, limit: Int = 500) -> [Hit] {
        (try? query.search(raw, limit: limit)) ?? []
    }

    public func start() {
        startLock.lock()
        if startedOnce || stopped {
            startLock.unlock()
            return
        }
        startedOnce = true
        startLock.unlock()

        loadCachedSnapshot()
        try? store.setMeta("last_run", String(Int(Date().timeIntervalSince1970)))

        // 有快照 + 上次退出时的事件 id + 24 小时内 → 用 FSEvents 回放补差量，
        // 不再每次启动全量重扫 90 秒。
        if startedFromCache, let saved = savedEventID, lastRunAge.map({ $0 < 86_400 }) ?? false {
            resumed = true
            setStatus(.ready)
            startWatchers(since: saved)
            log("resume since event \(saved)")
        } else {
            if !startedFromCache { setStatus(.starting) }
            scanQueue.async { [weak self] in self?.bootstrap() }
        }
    }

    /// 停止监听与后台扫描/增量队列，确保返回后不再访问底层 SQLite 文件。
    public func stop() {
        startLock.lock()
        stopped = true
        let scanner = activeScanner
        let activeWatchers = watchers
        watchers.removeAll()
        startLock.unlock()

        scanner?.cancel()
        for watcher in activeWatchers { watcher.stop() }

        dirtyLock.lock()
        dirtyPaths.removeAll()
        dirtyDirs.removeAll()
        flushScheduled = false
        dirtyLock.unlock()

        scanQueue.sync {}
        flushQueue.sync {}

        startLock.lock()
        let remainingWatchers = watchers
        watchers.removeAll()
        startLock.unlock()
        for watcher in remainingWatchers { watcher.stop() }
    }

    /// 手动触发一次全量重建（菜单用）。
    public func rebuildIndex() {
        guard !isStopped else { return }
        scanQueue.async { [weak self] in self?.bootstrap() }
    }

    /// 退出前把最后处理到的事件 id 落库，下次从这儿续。
    public func persistEventID() {
        let id = latestEventID
        guard id > persistedEventID else { return }
        try? store.setMeta("last_event_id", String(id))
        persistedEventID = id
    }

    private var savedEventID: UInt64? {
        guard let value = (try? store.meta("last_event_id")) ?? nil, let id = UInt64(value), id > 0 else {
            return nil
        }
        return id
    }

    private var lastRunAge: TimeInterval? {
        guard let value = (try? store.meta("last_run")) ?? nil, let seconds = Double(value) else {
            return nil
        }
        return Date().timeIntervalSince1970 - seconds
    }

    /// 冷启动先把上次的快照 mmap 进来，用户 1 秒内就能搜；
    /// 后台再扫描对账，补上关机期间的变化。
    private func loadCachedSnapshot() {
        guard let snap = Snapshot.loadMapped(from: snapshotURL),
              let roots = try? store.roots(), !roots.isEmpty else { return }
        let paths = Dictionary(uniqueKeysWithValues: roots.map { ($0.id, $0.path) })
        query.install(snap, roots: paths)
        if snap.count > 0 {
            let maxSnapID = UInt64(snap.record(at: snap.count - 1).id)
            if let recent = try? store.entriesAfter(id: maxSnapID) {
                for (id, lite) in recent {
                    query.delta.upsert(id, lite)
                }
            }
        }
        rootAnchors = roots.map { ($0.path, $0.id, $0.volumeSeq) }
        cachedCount = snap.count
        startedFromCache = true
        setStatus(.ready)
        log("cache ready: \(snap.count) entries gen=\(snap.generation)")
    }

    private func bootstrap() {
        if isStopped || isScanning { return }
        let started = Date()
        isScanning = true
        resumed = false
        log("bootstrap start")
        defer {
            startLock.lock()
            activeScanner = nil
            startLock.unlock()
            isScanning = false
        }
        do {
            try store.migrate()
            if isStopped { return }
            var rootIDs: [UInt64: String] = [:]
            var scanRoots: [(ScanRoot, RootSpec)] = []
            for spec in roots {
                let id = try store.upsertRoot(path: spec.path, volumeSeq: spec.volumeSeq, priority: spec.priority)
                rootIDs[id] = spec.path
                scanRoots.append((
                    ScanRoot(path: spec.path, volumeSeq: spec.volumeSeq, anchorID: id, excludeNames: ["node_modules"]),
                    spec
                ))
            }

            let generation = try store.nextGeneration()
            let sink = StoreSink(store: store, generation: generation)
            self.activeSink = sink
            let scanner = TreeScanner()
            startLock.lock()
            if stopped {
                startLock.unlock()
                return
            }
            activeScanner = scanner
            startLock.unlock()

            // 整次扫描一个事务：按目录自动提交会把 400 万行拆成 40 万次 commit。
            try store.transaction {
                for (root, _) in scanRoots.sorted(by: { $0.1.priority < $1.1.priority }) {
                    if isStopped { break }
                    if !startedFromCache { setStatus(.scanning(discovered: sink.inserted)) }
                    _ = scanner.scan(root: root, generation: generation, sink: sink)
                }
            }
            if isStopped { return }
            let pruned = (try? store.deleteStale(generation: generation)) ?? 0
            self.log("pruned \(pruned) stale entries")
            scanned = sink.inserted
            if !startedFromCache { setStatus(.scanning(discovered: scanned)) }

            self.log("scan done: \(sink.inserted) entries")
            self.generation = generation
            self.rootAnchors = scanRoots.map { ($0.0.path, $0.0.anchorID, $0.1.volumeSeq) }
            let reloadStart = Date()
            var snap: Snapshot? = try query.buildSnapshot(roots: rootIDs, generation: generation)
            log(String(format: "snapshot %.2fs (array)", Date().timeIntervalSince(reloadStart)))
            if isStopped { return }
            let writeStart = Date()
            var published = false
            if let snap {
                do {
                    try snap.write(to: snapshotURL)
                    if let mapped = Snapshot.loadMapped(from: snapshotURL), mapped.count == snap.count {
                        query.install(mapped, roots: rootIDs)
                        published = true
                    }
                    log(String(format: "snapshot file %.2fs, total %.1fs", Date().timeIntervalSince(writeStart), Date().timeIntervalSince(started)))
                } catch {
                    log("snapshot file 写入失败: \(error)")
                }
                if !published { query.install(snap, roots: rootIDs) }
                cachedCount = snap.count
            }
            snap = nil
            malloc_zone_pressure_relief(nil, 0)
            if isStopped { return }
            setStatus(.ready)
            restartWatchers()
        } catch {
            if isStopped { return }
            self.log("bootstrap error: \(error)")
            setStatus(.failed(String(describing: error)))
        }
    }

    deinit {
        startLock.lock()
        let activeWatchers = watchers
        watchers.removeAll()
        startLock.unlock()
        for watcher in activeWatchers { watcher.stop() }
    }

    private func log(_ message: String) {
        let line = "[findfast] \(Int(Date().timeIntervalSince1970)) \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
        let url = URL(fileURLWithPath: store.path)
            .deletingLastPathComponent()
            .appendingPathComponent("engine.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private func setStatus(_ value: EngineStatus) {
        statusLock.lock()
        _status = value
        statusLock.unlock()
    }
}

public enum DefaultRoots {
    /// `~`、`/Applications`、`/Volumes/*` 的本地非网络卷。
    public static func make() -> [RootSpec] {
        var out: [RootSpec] = []
        let home = NSHomeDirectory()
        out.append(RootSpec(path: home, priority: 0, volumeSeq: 0))
        if FileManager.default.fileExists(atPath: "/Applications") {
            out.append(RootSpec(path: "/Applications", priority: 1, volumeSeq: 1))
        }
        var seq: UInt8 = 2
        let volumes = (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []
        for name in volumes {
            let path = "/Volumes/" + name
            // 跳过符号链接（/Volumes/Macintosh HD -> / 会把整个根卷再扫一遍）
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { continue }
            var sfs = statfs()
            guard statfs(path, &sfs) == 0 else { continue }
            let type = withUnsafePointer(to: &sfs.f_fstypename) {
                $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) }
            }
            if ["smbfs", "nfs", "afpfs", "webdav"].contains(type) { continue }
            guard FileManager.default.isReadableFile(atPath: path) else { continue }
            out.append(RootSpec(path: path, priority: 2, volumeSeq: seq))
            seq &+= 1
        }
        return out
    }
}


// MARK: - 增量

extension Engine {
    private func startWatchers(since: UInt64 = UInt64.max) {
        for anchor in rootAnchors {
            if isStopped { return }
            let watcher = FSWatcher(paths: [anchor.path])
            // 从"现在"开始：since=0 会回放整部历史（实测几十万批）。
            _ = watcher.start(since: since) { [weak self] events in
                self?.enqueue(events)
            }
            startLock.lock()
            let cancelled = stopped
            if !cancelled {
                watchers.append(watcher)
            }
            startLock.unlock()
            if cancelled {
                watcher.stop()
                return
            }
            self.log("watch \(anchor.path) started=\(watcher.started) \(watcher.startError ?? "")")
        }
    }

    /// 把 delta 合进一份新快照：重建 → 落盘 → 换 mmap → 释放数组。
    private func compactSnapshot() {
        guard let roots = try? store.roots(), !roots.isEmpty else { return }
        let paths = Dictionary(uniqueKeysWithValues: roots.map { ($0.id, $0.path) })
        guard let builtSnap = try? query.buildSnapshot(roots: paths) else { return }
        var snap: Snapshot? = builtSnap
        do {
            try snap?.write(to: snapshotURL)
        } catch {
            snap = nil
            return // 写盘失败就保留 delta，下一轮再试
        }
        guard let mapped = Snapshot.loadMapped(from: snapshotURL), mapped.count == snap?.count else {
            snap = nil
            return
        }
        query.install(mapped, roots: paths)
        snap = nil
        query.delta.reset(keepingCapacity: false)
        malloc_zone_pressure_relief(nil, 0)
        log("delta compacted")
    }

    /// 根集合可能在扫描后变化（挂载新卷），统一重建，避免漏监听或留着旧根。
    private func restartWatchers() {
        startLock.lock()
        let oldWatchers = watchers
        watchers.removeAll()
        let cancelled = stopped
        startLock.unlock()
        for watcher in oldWatchers { watcher.stop() }
        guard !cancelled else { return }
        startWatchers(since: latestEventID > 0 ? latestEventID : UInt64.max)
    }

    private static func isNoisyEventPath(_ path: String) -> Bool {
        if path.contains("/Library/Application Support/com.sheva.findfast/") { return true }
        if path.contains("/node_modules/") || path.hasSuffix("/node_modules") { return true }
        // Electron/浏览器缓存目录动辄含数十万碎片文件，避免高频缓存写入拖慢用户文件实时索引
        if path.contains("/Cache/Cache_Data")
            || path.contains("/Code Cache/")
            || path.contains("/GPUCache/")
            || path.contains("/DawnGraphiteCache/")
            || path.contains("/DawnWebGPUCache/") {
            return true
        }
        return false
    }

    private func enqueue(_ events: [FSEvent]) {
        if isStopped { return }
        var filePaths: [String] = []
        var fullDirs: [String] = []
        for event in events {
            latestEventID = max(latestEventID, event.id)
            let drops = UInt32(kFSEventStreamEventFlagMustScanSubDirs)
                | UInt32(kFSEventStreamEventFlagUserDropped)
                | UInt32(kFSEventStreamEventFlagKernelDropped)
            if event.flags & drops != 0 { needsFullScan = true }
            if event.flags & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 {
                self.log("history replay done")
            }
        }
        if needsFullScan, !isScanning {
            needsFullScan = false
            scanQueue.async { [weak self] in self?.bootstrap() }
        }
        for event in events {
            let path = event.path
            if Self.isNoisyEventPath(path) { continue }
            if event.flags & UInt32(kFSEventStreamEventFlagRootChanged) != 0 {
                fullDirs.append(self.rootPath(containing: path) ?? path)
                continue
            }
            let parent = (path as NSString).deletingLastPathComponent
            if rootPath(containing: parent) != nil {
                // 精准记录变更文件路径（借助 kFSEventStreamCreateFlagFileEvents），
                // 避免把单文件变化放大成对 45 万文件目录的整目录重扫。
                filePaths.append(path)
            } else if rootPath(containing: path) != nil {
                fullDirs.append(path)
            }
        }

        guard !filePaths.isEmpty || !fullDirs.isEmpty else { return }
        dirtyLock.lock()
        dirtyPaths.formUnion(filePaths)
        dirtyDirs.formUnion(fullDirs)
        let shouldSchedule = !flushScheduled
        flushScheduled = true
        dirtyLock.unlock()
        if shouldSchedule {
            flushQueue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.flushDirty()
            }
        }
    }

    private func rootPath(containing path: String) -> String? {
        for anchor in rootAnchors where path == anchor.path || path.hasPrefix(anchor.path + "/") {
            return anchor.path
        }
        return nil
    }

    private func flushDirty() {
        if isStopped { return }
        dirtyLock.lock()
        let pendingFiles = dirtyPaths
        let pendingDirs = dirtyDirs
        dirtyPaths.removeAll(keepingCapacity: true)
        dirtyDirs.removeAll(keepingCapacity: true)
        dirtyLock.unlock()

        guard !pendingFiles.isEmpty || !pendingDirs.isEmpty else {
            dirtyLock.lock(); flushScheduled = false; dirtyLock.unlock()
            return
        }

        // 扫描/压实期间不并发写库，稍后重放
        if isScanning || status != .ready {
            dirtyLock.lock()
            dirtyPaths.formUnion(pendingFiles)
            dirtyDirs.formUnion(pendingDirs)
            dirtyLock.unlock()
            flushQueue.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.flushDirty() }
            return
        }

        let gen = (try? store.nextGeneration()) ?? generation
        self.generation = gen
        let orderedFiles = pendingFiles.sorted { $0.count < $1.count }
        let orderedDirs = pendingDirs.sorted { $0.count < $1.count }
        var followUpDirs: [String] = []

        // 整批合并为单事务：单文件事件直接 O(1) lstat 对账，仅新建目录/根事件才浅扫目录
        try? store.transaction {
            for filePath in orderedFiles {
                if let newDir = reconcilePath(filePath, generation: gen) {
                    followUpDirs.append(newDir)
                }
            }
            for dirPath in orderedDirs {
                guard let (dirID, resolvedPath, volumeSeq) = resolveDirectory(dirPath, createMissing: false, generation: gen) else { continue }
                let spawned = shallowRescan(resolvedPath, dirID: dirID, volumeSeq: volumeSeq, generation: gen)
                followUpDirs.append(contentsOf: spawned)
            }
        }
        if !followUpDirs.isEmpty {
            dirtyLock.lock()
            dirtyDirs.formUnion(followUpDirs)
            dirtyLock.unlock()
        }

        // delta 攒到 10 万条、且距上次压实超过 5 分钟才在事务外重建快照，
        // 避免在事务锁内长时间构建 420 万条快照。
        if query.delta.shouldCompact(100_000), Date().timeIntervalSince(lastCompaction) > 300 {
            lastCompaction = Date()
            compactSnapshot()
        }

        if latestEventID > persistedEventID, Date().timeIntervalSince(lastPersist) > 3 {
            lastPersist = Date()
            persistEventID()
        }

        dirtyLock.lock()
        let more = !dirtyPaths.isEmpty || !dirtyDirs.isEmpty
        if !more { flushScheduled = false }
        dirtyLock.unlock()
        if more {
            flushQueue.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.flushDirty() }
        }
    }

    /// 精确对账单个文件/目录路径（lstat + 索引单行查改），毫秒级完成，不受大目录兄弟条目数量影响。
    /// 若发现新建目录，返回其路径供下一轮浅扫补齐内部子项。
    private func reconcilePath(_ path: String, generation: UInt64) -> String? {
        let parentPath = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != "node_modules" else { return nil }

        var st = stat()
        let exists = (lstat(path, &st) == 0)

        guard let (parentID, _, volumeSeq) = resolveDirectory(parentPath, createMissing: exists, generation: generation) else {
            return nil
        }

        if !exists {
            guard let existing = try? store.childMeta(parentID: parentID, nameRaw: name) else { return nil }
            if existing.kind == .directory {
                try? store.deleteSubtree(existing.id)
            } else {
                try? store.deleteEntry(id: existing.id)
            }
            query.delta.remove(existing.id)
            return nil
        }

        let mode = st.st_mode & S_IFMT
        let kind: EntryKind
        switch mode {
        case S_IFREG: kind = .file
        case S_IFDIR: kind = .directory
        case S_IFLNK: kind = .symlink
        default: kind = .other
        }

        let mtimeNS = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        let ctimeNS = Int64(st.st_birthtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_birthtimespec.tv_nsec)
        let size = kind == .directory ? 0 : Int64(st.st_size)
        let hiddenFlag: UInt32 = ((st.st_flags & UInt32(UF_HIDDEN)) != 0 || name.hasPrefix(".")) ? 1 : 0

        if kind == .directory {
            if let existing = try? store.childMeta(parentID: parentID, nameRaw: name), existing.kind == .directory {
                return nil
            }
            if let newDirID = try? store.beginDirectory(
                parentID: parentID,
                name: name,
                fileID: UInt64(st.st_ino),
                volumeSeq: volumeSeq,
                path: path,
                generation: generation
            ) {
                let lite = EntryLite(
                    key: normalizeKey(name),
                    kind: .directory,
                    size: 0,
                    mtimeSec: mtimeNS / 1_000_000_000,
                    flags: hiddenFlag
                )
                query.delta.upsert(newDirID, lite)
                return path
            }
            return nil
        }

        if let existing = try? store.childMeta(parentID: parentID, nameRaw: name),
           existing.kind == kind,
           existing.size == size,
           existing.mtimeNS == mtimeNS,
           existing.flags == hiddenFlag {
            return nil
        }

        let scannedEntry = ScannedEntry(
            name: name,
            kind: kind,
            fileID: UInt64(st.st_ino),
            size: size,
            mtimeNS: mtimeNS,
            ctimeNS: ctimeNS,
            flags: hiddenFlag
        )
        try? store.addEntries([scannedEntry], parentID: parentID, generation: generation)
        if let id = try? store.childID(parentID: parentID, nameRaw: name) {
            let lite = EntryLite(
                key: normalizeKey(name),
                kind: kind,
                size: size,
                mtimeSec: mtimeNS / 1_000_000_000,
                flags: hiddenFlag
            )
            query.delta.upsert(id, lite)
        }
        return nil
    }

    /// 把绝对路径解析成目录条目 id（沿根向下逐段查询；可选补建缺失的中间目录）。
    private func resolveDirectory(_ path: String, createMissing: Bool, generation: UInt64) -> (UInt64, String, UInt8)? {
        for anchor in rootAnchors where path == anchor.path || path.hasPrefix(anchor.path + "/") {
            if path == anchor.path { return (anchor.id, anchor.path, anchor.volumeSeq) }
            let relative = String(path.dropFirst(anchor.path.count + 1))
            var current = anchor.id
            var currentPath = anchor.path
            for component in relative.split(separator: "/") {
                let name = String(component)
                currentPath = currentPath.hasSuffix("/") ? (currentPath + name) : (currentPath + "/" + name)
                if let next = try? store.childID(parentID: current, nameRaw: name) {
                    current = next
                    continue
                }
                guard createMissing else { return nil }
                var st = stat()
                guard lstat(currentPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
                guard let created = try? store.beginDirectory(
                    parentID: current,
                    name: name,
                    fileID: UInt64(st.st_ino),
                    volumeSeq: anchor.volumeSeq,
                    path: currentPath,
                    generation: generation
                ) else { return nil }
                let mtimeSec = Int64(st.st_mtimespec.tv_sec)
                let hiddenFlag: UInt32 = ((st.st_flags & UInt32(UF_HIDDEN)) != 0 || name.hasPrefix(".")) ? 1 : 0
                query.delta.upsert(created, EntryLite(key: normalizeKey(name), kind: .directory, size: 0, mtimeSec: mtimeSec, flags: hiddenFlag))
                current = created
            }
            return (current, path, anchor.volumeSeq)
        }
        return nil
    }

    private func shallowRescan(_ path: String, dirID: UInt64, volumeSeq: UInt8, generation: UInt64) -> [String] {
        let before = (try? store.childrenFull(parentID: dirID)) ?? []
        var beforeByName: [String: IndexStore.ChildSnapshot] = [:]
        beforeByName.reserveCapacity(before.count)
        for item in before { beforeByName[item.nameRaw] = item }

        let entries: [DirEntry]
        do {
            entries = try DirectoryLister.list(path: path)
        } catch {
            return []
        }

        var diskNames: Set<String> = []
        diskNames.reserveCapacity(entries.count)
        var changedFiles: [ScannedEntry] = []
        var newSubdirs: [String] = []

        for entry in entries {
            if entry.kind == .directory, entry.name == "node_modules" { continue }
            diskNames.insert(entry.name)
            if entry.kind == .directory {
                if let existing = beforeByName[entry.name], existing.kind == .directory {
                    // 目录本身仍在，无需反复 UPDATE
                    continue
                }
                let childPath = path.hasSuffix("/") ? (path + entry.name) : (path + "/" + entry.name)
                if let newDirID = try? store.beginDirectory(
                    parentID: dirID,
                    name: entry.name,
                    fileID: entry.fileID,
                    volumeSeq: volumeSeq,
                    path: childPath,
                    generation: generation
                ) {
                    let lite = EntryLite(
                        key: normalizeKey(entry.name),
                        kind: .directory,
                        size: 0,
                        mtimeSec: entry.mtimeNS / 1_000_000_000,
                        flags: entry.flags
                    )
                    query.delta.upsert(newDirID, lite)
                    newSubdirs.append(childPath)
                }
            } else {
                if let existing = beforeByName[entry.name],
                   existing.kind == entry.kind,
                   existing.size == entry.size,
                   existing.mtimeNS == entry.mtimeNS,
                   existing.flags == entry.flags {
                    // 未变化的文件不写库，避免无谓消耗 SQLite 写入和 AUTOINCREMENT
                    continue
                }
                changedFiles.append(
                    ScannedEntry(
                        name: entry.name,
                        kind: entry.kind,
                        fileID: entry.fileID,
                        size: entry.size,
                        mtimeNS: entry.mtimeNS,
                        ctimeNS: entry.ctimeNS,
                        flags: entry.flags
                    )
                )
            }
        }

        if !changedFiles.isEmpty {
            try? store.addEntries(changedFiles, parentID: dirID, generation: generation)
            for file in changedFiles {
                if let id = try? store.childID(parentID: dirID, nameRaw: file.name) {
                    let lite = EntryLite(
                        key: normalizeKey(file.name),
                        kind: file.kind,
                        size: file.size,
                        mtimeSec: file.mtimeNS / 1_000_000_000,
                        flags: file.flags
                    )
                    query.delta.upsert(id, lite)
                }
            }
        }

        // 删除磁盘上已消失的子项
        for item in before where !diskNames.contains(item.nameRaw) {
            if item.kind == .directory {
                try? store.deleteSubtree(item.id)
            } else {
                try? store.deleteEntry(id: item.id)
            }
            query.delta.remove(item.id)
        }
        return newSubdirs
    }
}
