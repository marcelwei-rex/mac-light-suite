import Foundation
import Darwin

public struct ScanRoot: Sendable, Equatable {
    public var path: String
    public var volumeSeq: UInt8
    public var anchorID: UInt64
    public var excludeNames: Set<String>

    public init(path: String, volumeSeq: UInt8, anchorID: UInt64, excludeNames: Set<String> = []) {
        self.path = path
        self.volumeSeq = volumeSeq
        self.anchorID = anchorID
        self.excludeNames = excludeNames
    }
}

/// 扫描结果接收端。实现方负责入库与代次清理；扫描器只负责遍历。
public protocol ScanSink: AnyObject {
    /// 登记一个目录（父目录下的一条目录项），返回其 entry_id。
    func beginDirectory(
        parentID: UInt64,
        name: String,
        fileID: UInt64,
        volumeSeq: UInt8,
        path: String
    ) -> UInt64

    /// 一个目录下的非目录条目。
    func addEntries(_ entries: [ScannedEntry], parentID: UInt64)

    /// 目录枚举结束；`complete == true` 时才可以做代次删除。
    func endDirectory(_ id: UInt64, generation: UInt64, complete: Bool)
}

public struct ScanStats: Sendable, Equatable {
    public var files = 0
    public var dirs = 0
    public var errors = 0
    public var maxConcurrentDirs = 0
    public init() {}
}

public struct Fsid: Hashable, Sendable {
    public var a: Int32
    public var b: Int32
    public init(_ s: statfs) {
        a = s.f_fsid.val.0
        b = s.f_fsid.val.1
    }
}

private struct DirTask: Sendable {
    var path: String
    var id: UInt64
}

private final class UncheckedSinkBox: @unchecked Sendable {
    let sink: ScanSink
    init(_ sink: ScanSink) { self.sink = sink }
}

/// 固定线程池 + 共享栈。工作线程按路径打开目录（不跨队列持有 fd），
/// 因此不存在"持 fd 等 fd 名额"的死锁。
public final class TreeScanner: @unchecked Sendable {
    private let workers: Int
    private let batchSize: Int
    private let cond = NSCondition()
    private var stack: [DirTask] = []
    private var active = 0
    private var cancelled = false
    private var activeDirs = 0
    private var stats = ScanStats()

    public init(workers: Int = min(ProcessInfo.processInfo.activeProcessorCount, 8), batchSize: Int = 2000) {
        self.workers = max(1, workers)
        self.batchSize = batchSize
    }

    public func cancel() {
        cond.lock()
        cancelled = true
        cond.broadcast()
        cond.unlock()
    }

    public func scan(root: ScanRoot, generation: UInt64, sink: ScanSink) -> ScanStats {
        cond.lock()
        stack = [DirTask(path: root.path, id: root.anchorID)]
        active = 0
        cancelled = false
        stats = ScanStats()
        cond.unlock()

        let sinkBox = UncheckedSinkBox(sink)
        let sinkLock = NSLock()
        let statsLock = NSLock()
        let group = DispatchGroup()

        for _ in 0..<workers {
            group.enter()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.workerLoop(root: root, generation: generation, sink: sinkBox.sink, sinkLock: sinkLock, statsLock: statsLock)
                group.leave()
            }
        }
        group.wait()

        cond.lock()
        let final = stats
        cond.unlock()
        return final
    }

    // MARK: - 工作线程

    private func workerLoop(root: ScanRoot, generation: UInt64, sink: ScanSink, sinkLock: NSLock, statsLock: NSLock) {
        while let task = popTask() {
            defer { finishTask() }
            scanOneDirectory(task: task, root: root, generation: generation, sink: sink, sinkLock: sinkLock, statsLock: statsLock)
        }
    }

    private func scanOneDirectory(
        task: DirTask,
        root: ScanRoot,
        generation: UInt64,
        sink: ScanSink,
        sinkLock: NSLock,
        statsLock: NSLock
    ) {
        var complete = false
        defer {
            sinkLock.lock()
            sink.endDirectory(task.id, generation: generation, complete: complete)
            sinkLock.unlock()
        }

        let fd = open(task.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            statsLock.lock(); stats.errors += 1; statsLock.unlock()
            return
        }
        defer { close(fd) }

        var sfs = statfs()
        let rootFsid: Fsid
        if fstatfs(fd, &sfs) == 0 {
            rootFsid = Fsid(sfs)
        } else {
            statsLock.lock(); stats.errors += 1; statsLock.unlock()
            return
        }

        var entries: [DirEntry]
        do {
            entries = try DirectoryLister.list(fd: fd, path: task.path)
        } catch {
            entries = fallbackList(path: task.path)
            if entries.isEmpty {
                statsLock.lock(); stats.errors += 1; statsLock.unlock()
                return
            }
        }
        complete = true

        var batch: [ScannedEntry] = []
        var subdirs: [DirTask] = []
        var fileCount = 0
        var dirCount = 0

        for entry in entries {
            if root.excludeNames.contains(entry.name) { continue }
            if entry.name == "." || entry.name == ".." { continue }

            let childPath = task.path.hasSuffix("/")
                ? task.path + entry.name
                : task.path + "/" + entry.name

            if entry.kind == .directory {
                guard let childFsid = fsid(at: childPath), childFsid == rootFsid else { continue }
                sinkLock.lock()
                let childID = sink.beginDirectory(
                    parentID: task.id,
                    name: entry.name,
                    fileID: entry.fileID,
                    volumeSeq: root.volumeSeq,
                    path: childPath
                )
                sinkLock.unlock()
                subdirs.append(DirTask(path: childPath, id: childID))
                dirCount += 1
            } else {
                batch.append(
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
                if entry.kind == .file { fileCount += 1 }
                if batch.count >= batchSize {
                    sinkLock.lock()
                    sink.addEntries(batch, parentID: task.id)
                    sinkLock.unlock()
                    batch.removeAll(keepingCapacity: true)
                }
            }
        }
        if !batch.isEmpty {
            sinkLock.lock()
            sink.addEntries(batch, parentID: task.id)
            sinkLock.unlock()
        }

        substats { s in
            s.files += fileCount
            s.dirs += dirCount
        }
        pushTasks(subdirs)
    }

    /// `getattrlistbulk` 不支持的卷（如部分 exFAT 配置）用 readdir 降级。
    private func fallbackList(path: String) -> [DirEntry] {
        guard let dir = opendir(path) else { return [] }
        defer { closedir(dir) }
        var out: [DirEntry] = []
        while let ent = readdir(dir) {
            let name = withUnsafePointer(to: ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            var st = stat()
            let full = path.hasSuffix("/") ? path + name : path + "/" + name
            guard lstat(full, &st) == 0 else { continue }
            let kind: EntryKind
            switch st.st_mode & S_IFMT {
            case S_IFDIR: kind = .directory
            case S_IFLNK: kind = .symlink
            case S_IFREG: kind = .file
            default: kind = .other
            }
            out.append(
                DirEntry(
                    name: name,
                    kind: kind,
                    fileID: UInt64(st.st_ino),
                    devID: UInt32(truncatingIfNeeded: st.st_dev),
                    size: Int64(st.st_size),
                    mtimeNS: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
                    ctimeNS: Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec),
                    flags: name.hasPrefix(".") ? 1 : 0
                )
            )
        }
        return out
    }

    private func fsid(at path: String) -> Fsid? {
        var sfs = statfs()
        guard statfs(path, &sfs) == 0 else { return nil }
        return Fsid(sfs)
    }

    // MARK: - 队列

    private func popTask() -> DirTask? {
        cond.lock()
        defer { cond.unlock() }
        while stack.isEmpty && active > 0 && !cancelled {
            cond.wait()
        }
        if stack.isEmpty || cancelled { return nil }
        let task = stack.removeLast()
        active += 1
        activeDirs += 1
        stats.maxConcurrentDirs = max(stats.maxConcurrentDirs, activeDirs)
        return task
    }

    private func finishTask() {
        cond.lock()
        active -= 1
        activeDirs -= 1
        if stack.isEmpty && active == 0 { cond.broadcast() }
        cond.unlock()
    }

    private func pushTasks(_ tasks: [DirTask]) {
        guard !tasks.isEmpty else { return }
        cond.lock()
        stack.append(contentsOf: tasks)
        cond.broadcast()
        cond.unlock()
    }

    private func substats(_ body: (inout ScanStats) -> Void) {
        cond.lock()
        body(&stats)
        cond.unlock()
    }
}
