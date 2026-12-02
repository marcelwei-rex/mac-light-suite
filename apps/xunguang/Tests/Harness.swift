import Foundation
import Darwin

/// 极简测试 harness：本机 CLT 没有 XCTest。
public final class Harness: @unchecked Sendable {
    public static let shared = Harness()

    private var total = 0
    private var failures: [(name: String, detail: String)] = []
    private let filter: String?

    private init() {
        let env = ProcessInfo.processInfo.environment["FILTER"] ?? ""
        filter = env.isEmpty ? nil : env
    }

    public func test(_ name: String, _ body: () throws -> Void) {
        if let f = filter, !name.contains(f) { return }
        total += 1
        currentTest = name
        do {
            try body()
        } catch {
            failures.append((name, "抛出异常: \(error)"))
        }
    }

    public func recordFailure(_ detail: String) {
        failures.append((currentTest, detail))
    }

    public var failureCount: Int { failures.count }

    public func finish() -> Never {
        for f in failures {
            print("FAIL \(f.name): \(f.detail)")
        }
        print("PASS \(total - failures.count) / FAIL \(failures.count)")
        exit(failures.isEmpty ? 0 : 1)
    }
}

nonisolated(unsafe) public var currentTest = ""

public func test(_ name: String, _ body: @escaping () throws -> Void) {
    Harness.shared.test(name, body)
}

public func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    if actual != expected {
        Harness.shared.recordFailure("\(message): 期望 \(expected)，实际 \(actual)")
    }
}

public func expectTrue(_ condition: Bool, _ message: String) {
    if !condition {
        Harness.shared.recordFailure("\(message): 条件为假")
    }
}
