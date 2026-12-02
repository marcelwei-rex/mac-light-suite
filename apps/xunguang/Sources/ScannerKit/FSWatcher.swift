import Foundation
import CoreServices

public struct FSEvent: Sendable, Equatable {
    public var path: String
    public var flags: UInt32
    public var id: UInt64
}

/// 每个索引根一条路径流。事件只是"失效通知"，调用方据此对账，不把它当操作日志。
///
/// 注意：本机验证 `FSEventStreamSetDispatchQueue` 单独使用时回调不来（macOS 26），
/// 所以用"专用线程 + CFRunLoop + ScheduleWithRunLoop"的经典方式。
public final class FSWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let paths: [String]
    private let latency: Double
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var handler: (([FSEvent]) -> Void)?
    private var lastID: UInt64 = 0
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    public private(set) var started = false
    public private(set) var callbackCount = 0
    public private(set) var startError: String?

    public init(paths: [String], latency: Double = 0.2) {
        self.paths = paths
        self.latency = latency
    }

    public var latestEventID: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return lastID
    }

    @discardableResult
    public func start(since: UInt64 = 0, onEvents: @escaping ([FSEvent]) -> Void) -> String? {
        handler = onEvents
        let resolved = paths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, eventIDs in
            guard let info else { return }
            let watcher = Unmanaged<FSWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            var events: [FSEvent] = []
            events.reserveCapacity(count)
            for i in 0..<count where i < paths.count {
                events.append(FSEvent(path: paths[i], flags: eventFlags[i], id: eventIDs[i]))
            }
            watcher.deliver(events)
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            nil,
            callback,
            &context,
            resolved as CFArray,
            FSEventStreamEventId(since),
            latency,
            flags
        ) else {
            startError = "FSEventStreamCreate 失败"
            return nil
        }
        self.stream = stream
        // 本机验证：dispatch queue 与自建线程 runloop 都收不到回调，
        // 只有主 runloop 能收到，因此统一挂到主 runloop。
        FSEventStreamScheduleWithRunLoop(stream, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let ok = FSEventStreamStart(stream)
        lock.lock()
        started = ok
        if !ok { startError = "FSEventStreamStart 失败" }
        lock.unlock()
        return Self.deviceUUID(for: resolved.first)
    }

    deinit { stop() }

    public func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private func deliver(_ events: [FSEvent]) {
        lock.lock()
        callbackCount += 1
        for event in events where event.id != 0 {
            lastID = max(lastID, event.id)
        }
        lock.unlock()
        if let handler { handler(events) }
    }

    private static func deviceUUID(for path: String?) -> String? {
        guard let path else { return nil }
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        guard let uuid = FSEventsCopyUUIDForDevice(st.st_dev) else { return nil }
        let cf = uuid as CFUUID
        return CFUUIDCreateString(nil, cf) as String
    }
}
