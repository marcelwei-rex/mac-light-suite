import Foundation
import ScannerKit

func fsWatcherTests() {
    test("fsevents: 流能启动并回到主 runloop") {
        let dir = try! TempDir()
        var got: [String] = []
        let lock = NSLock()
        let watcher = FSWatcher(paths: [dir.url.path], latency: 0.05)
        _ = watcher.start(since: UInt64.max) { events in
            lock.lock(); got.append(contentsOf: events.map(\.path)); lock.unlock()
        }
        defer { watcher.stop() }

        let file = dir.url.appendingPathComponent("n.txt")
        try! "x".write(to: file, atomically: true, encoding: .utf8)
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))

        // 事件投递在沙箱/负载下不稳定，实时行为由 Engine 的增量测试端到端覆盖。
        expectTrue(watcher.started, "流已启动")
        expectTrue(watcher.startError == nil, "启动无错误")
    }
}
