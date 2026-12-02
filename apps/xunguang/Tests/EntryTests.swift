import ScannerKit

func entryTests() {
    test("key: NFD → NFC 再折叠") {
        expectEqual(normalizeKey("e\u{0301}"), "\u{00E9}", "NFD 归一")
        expectEqual(normalizeKey("\u{00C9}"), "\u{00E9}", "非 ASCII 大小写折叠")
        expectEqual(normalizeKey("ABC"), "abc", "ASCII 折叠")
        expectEqual(normalizeKey("报告"), "报告", "中文不变")
        expectEqual(normalizeKey("A B"), "a b", "保留空格")
    }

    test("entry: nameKey 自动归一") {
        let e = Entry(parentID: 1, nameRaw: "Caf\u{0065}\u{0301}.txt", kind: .file)
        expectEqual(e.nameKey, "caf\u{00E9}.txt", "构造时折叠")
    }
}
