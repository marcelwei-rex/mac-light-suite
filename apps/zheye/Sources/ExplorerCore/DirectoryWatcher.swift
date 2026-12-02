import Foundation

/// 轻量级目录变化监听（DispatchSource + 120ms 防抖），外部增删改文件时自动刷新
public final class DirectoryWatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var fileDescriptor: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private let queue = DispatchQueue(label: "com.sheva.tabexplorer.dirwatcher", qos: .utility)
    private var pendingWork: DispatchWorkItem?
    private var onChange: (@MainActor @Sendable () -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public func watch(directory url: URL, onChange: @escaping @MainActor @Sendable () -> Void) {
        stop()

        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            self?.scheduleNotification()
        }
        src.setCancelHandler {
            close(fd)
        }

        lock.lock()
        self.onChange = onChange
        self.fileDescriptor = fd
        self.source = src
        lock.unlock()

        src.resume()
    }

    public func stop() {
        lock.lock()
        let oldWork = pendingWork
        let oldSource = source
        pendingWork = nil
        source = nil
        fileDescriptor = -1
        onChange = nil
        lock.unlock()

        oldWork?.cancel()
        oldSource?.cancel()
    }

    private func scheduleNotification() {
        lock.lock()
        pendingWork?.cancel()
        let callback = self.onChange
        let work = DispatchWorkItem {
            guard let callback else { return }
            Task { @MainActor in
                callback()
            }
        }
        pendingWork = work
        lock.unlock()

        queue.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }
}
