import ScannerKit

// 注意：Swift 只允许 main.swift 有顶层代码。
// 后续任务的测试片段都放进各自的 `func xxxTests()`，并在这里调用。

test("harness: 断言可用") {
    expectEqual(1 + 1, 2, "算术")
}

entryTests()
directoryListerTests()
treeScannerTests()
indexStoreTests()
pathBuilderTests()
queryParserTests()
queryEngineTests()
engineTests()
fsWatcherTests()
snapshotFileTests()
ffTests()

Harness.shared.finish()
