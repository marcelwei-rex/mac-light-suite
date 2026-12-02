import Foundation

/// 唯一临时目录；`deinit` 时删除。
public final class TempDir {
    public let url: URL

    public init() throws {
        // 用 /tmp：FSEvents 对 /var/folders 下的临时目录不投递事件（已验证）。
        let base = URL(fileURLWithPath: "/private/tmp")
            .appendingPathComponent("findfast-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = base
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

/// 10ms 轮询等待，超时记一次失败。
public func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        // 主 runloop 是 FSEvents 的回调载体，测试里必须泵一下。
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    if !condition() {
        Harness.shared.recordFailure("waitUntil 超时（\(timeout)s）")
    }
}

/// 按 `[相对路径: 内容]` 建临时树；路径以 `/` 结尾则建目录。
@discardableResult
public func makeTree(_ spec: [String: String]) throws -> URL {
    let dir = try TempDir()
    for (path, content) in spec {
        let full = dir.url.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: full.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if path.hasSuffix("/") {
            try FileManager.default.createDirectory(at: full, withIntermediateDirectories: true)
        } else {
            try content.write(to: full, atomically: true, encoding: .utf8)
        }
    }
    return dir.url
}
