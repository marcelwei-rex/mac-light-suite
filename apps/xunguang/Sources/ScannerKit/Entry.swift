import Foundation

public enum EntryKind: UInt8, Sendable, Equatable {
    case file = 0
    case directory = 1
    case symlink = 2
    case other = 3
}

/// 一条目录项。身份是 `id`（entries.id），不是 fileID：
/// 硬链接共享 fileID，但各自是独立目录项。
public struct Entry: Sendable, Equatable {
    public var id: UInt64
    public var parentID: UInt64
    public var nameRaw: String
    public var nameKey: String
    public var kind: EntryKind
    public var size: Int64
    public var mtimeNS: Int64
    public var ctimeNS: Int64
    public var flags: UInt32
    public var fileID: UInt64
    public var volumeSeq: UInt8

    public init(
        id: UInt64 = 0,
        parentID: UInt64,
        nameRaw: String,
        kind: EntryKind,
        size: Int64 = 0,
        mtimeNS: Int64 = 0,
        ctimeNS: Int64 = 0,
        flags: UInt32 = 0,
        fileID: UInt64 = 0,
        volumeSeq: UInt8 = 0
    ) {
        self.id = id
        self.parentID = parentID
        self.nameRaw = nameRaw
        self.nameKey = normalizeKey(nameRaw)
        self.kind = kind
        self.size = size
        self.mtimeNS = mtimeNS
        self.ctimeNS = ctimeNS
        self.flags = flags
        self.fileID = fileID
        self.volumeSeq = volumeSeq
    }
}

/// 快照 / delta 视角的轻量条目：只保留检索与过滤需要的字段。
public struct EntryLite: Sendable, Equatable {
    public var key: String
    public var kind: EntryKind
    public var size: Int64
    public var mtimeSec: Int64
    public var flags: UInt32

    public init(key: String, kind: EntryKind, size: Int64, mtimeSec: Int64, flags: UInt32) {
        self.key = normalizeKey(key)
        self.kind = kind
        self.size = size
        self.mtimeSec = mtimeSec
        self.flags = flags
    }

    public init(entry: Entry) {
        self.init(
            key: entry.nameRaw,
            kind: entry.kind,
            size: entry.size,
            mtimeSec: entry.mtimeNS / 1_000_000_000,
            flags: entry.flags
        )
    }
}

/// 扫描器产出的原始条目（还没有 entry_id）。
public struct ScannedEntry: Sendable, Equatable {
    public var name: String
    public var kind: EntryKind
    public var fileID: UInt64
    public var size: Int64
    public var mtimeNS: Int64
    public var ctimeNS: Int64
    public var flags: UInt32

    public init(
        name: String,
        kind: EntryKind,
        fileID: UInt64,
        size: Int64,
        mtimeNS: Int64,
        ctimeNS: Int64,
        flags: UInt32
    ) {
        self.name = name
        self.kind = kind
        self.fileID = fileID
        self.size = size
        self.mtimeNS = mtimeNS
        self.ctimeNS = ctimeNS
        self.flags = flags
    }
}

/// 检索键：NFC 归一 + Unicode 大小写折叠。入库与查询都走这一个函数。
public func normalizeKey(_ raw: String) -> String {
    // 不用 locale 相关的 folding：土耳其语环境下 "FILE" 会折成 "fıle"。
    // lowercased() 走 Unicode 默认大小写映射，与区域设置无关。
    raw.precomposedStringWithCanonicalMapping.lowercased()
}
