import Foundation
import Darwin

/// `getattrlistbulk` 的属性位（取自 sys/attr.h）。
/// Swift 拿不到 C 宏，这里显式抄写；改动前先对照 SDK 头文件。
enum AttrBit {
    static let bitmapCount: UInt16 = 5
    static let cmnName: UInt32 = 0x0000_0001
    static let cmnDevID: UInt32 = 0x0000_0002
    static let cmnObjType: UInt32 = 0x0000_0008
    static let cmnCrTime: UInt32 = 0x0000_0200
    static let cmnModTime: UInt32 = 0x0000_0400
    static let cmnChgTime: UInt32 = 0x0000_0800
    static let cmnFlags: UInt32 = 0x0004_0000
    static let cmnFileID: UInt32 = 0x0200_0000
    static let cmnReturned: UInt32 = 0x8000_0000
    static let fileDataLength: UInt32 = 0x0000_0200

    static let ufHidden: UInt32 = 0x0000_8000
}

/// 与 C 的 `struct attrlist` 同布局：2×u16 + 5×u32 = 24B。
struct AttrListLayout {
    var bitmapcount: UInt16 = AttrBit.bitmapCount
    var reserved: UInt16 = 0
    var commonattr: UInt32 = 0
    var volattr: UInt32 = 0
    var dirattr: UInt32 = 0
    var fileattr: UInt32 = 0
    var forkattr: UInt32 = 0
}

public struct DirEntry: Sendable, Equatable {
    public var name: String
    public var kind: EntryKind
    public var fileID: UInt64
    public var devID: UInt32
    public var size: Int64
    public var mtimeNS: Int64
    public var ctimeNS: Int64
    public var flags: UInt32

    public init(
        name: String,
        kind: EntryKind,
        fileID: UInt64,
        devID: UInt32,
        size: Int64,
        mtimeNS: Int64,
        ctimeNS: Int64,
        flags: UInt32
    ) {
        self.name = name
        self.kind = kind
        self.fileID = fileID
        self.devID = devID
        self.size = size
        self.mtimeNS = mtimeNS
        self.ctimeNS = ctimeNS
        self.flags = flags
    }
}

public enum ListError: Error, Equatable, CustomStringConvertible {
    case openFailed(path: String, errno: Int32)
    case listFailed(path: String, errno: Int32)

    public var description: String {
        switch self {
        case let .openFailed(path, errno): return "open 失败 \(path): errno \(errno)"
        case let .listFailed(path, errno): return "getattrlistbulk 失败 \(path): errno \(errno)"
        }
    }
}

/// 单目录批量读取。返回缓冲区的布局（已逐字节验证）：
///
///     +0   u32 length（含自身）
///     +4   attribute_set_t（5×u32，20B）
///     +24  属性按 bitmap 升序、4 字节对齐打包；64 位字段可能非 8 对齐
///     ...  名字字节位于所有定长属性之后
///
/// `attrreference.attr_dataoffset` 相对**它自身**，不是相对记录起点。
public enum DirectoryLister {
    private static let bufferSize = 256 * 1024

    public static func list(path: String) throws -> [DirEntry] {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else {
            throw ListError.openFailed(path: path, errno: errno)
        }
        defer { close(fd) }
        return try list(fd: fd, path: path)
    }

    public static func list(fd: Int32, path: String = "<fd>") throws -> [DirEntry] {
        var alist = AttrListLayout()
        alist.commonattr = AttrBit.cmnReturned
            | AttrBit.cmnName
            | AttrBit.cmnDevID
            | AttrBit.cmnObjType
            | AttrBit.cmnCrTime
            | AttrBit.cmnModTime
            | AttrBit.cmnChgTime
            | AttrBit.cmnFlags
            | AttrBit.cmnFileID
        alist.fileattr = AttrBit.fileDataLength

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var result: [DirEntry] = []
        while true {
            let count = withUnsafeMutablePointer(to: &alist) { listPtr -> Int32 in
                getattrlistbulk(fd, UnsafeMutableRawPointer(listPtr), buffer, bufferSize, 0)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw ListError.listFailed(path: path, errno: errno)
            }
            if count == 0 { break }

            var cursor = buffer
            for _ in 0..<count {
                let length = cursor.loadUnaligned(as: UInt32.self)
                guard length >= 24, Int(length) <= bufferSize else { break }

                let common = cursor.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
                let fileattr = cursor.loadUnaligned(fromByteOffset: 16, as: UInt32.self)

                var offset = 24
                var name = ""
                var devID: UInt32 = 0
                var objType: UInt32 = 0
                var mtimeNS: Int64 = 0
                var ctimeNS: Int64 = 0
                var fileID: UInt64 = 0
                var flags: UInt32 = 0
                var size: Int64 = 0

                if common & AttrBit.cmnName != 0 {
                    let dataOffset = cursor.loadUnaligned(fromByteOffset: offset, as: Int32.self)
                    let attrLength = cursor.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
                    if attrLength > 0 {
                        let start = cursor + offset + Int(dataOffset)
                        let byteCount = Int(attrLength) - 1
                        name = String(
                            decoding: UnsafeRawBufferPointer(start: start, count: byteCount),
                            as: UTF8.self
                        )
                    }
                    offset += 8
                }
                if common & AttrBit.cmnDevID != 0 {
                    devID = cursor.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                    offset += 4
                }
                if common & AttrBit.cmnObjType != 0 {
                    objType = cursor.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                    offset += 4
                }
                if common & AttrBit.cmnCrTime != 0 {
                    ctimeNS = Self.timestampNS(cursor, at: offset)
                    offset += 16
                }
                if common & AttrBit.cmnModTime != 0 {
                    mtimeNS = Self.timestampNS(cursor, at: offset)
                    offset += 16
                }
                if common & AttrBit.cmnChgTime != 0 {
                    offset += 16
                }
                if common & AttrBit.cmnFlags != 0 {
                    flags = cursor.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                    offset += 4
                }
                if common & AttrBit.cmnFileID != 0 {
                    fileID = cursor.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                    offset += 8
                }
                if fileattr & AttrBit.fileDataLength != 0, offset + 8 <= Int(length) {
                    size = Int64(bitPattern: cursor.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                    offset += 8
                }

                let kind = Self.kind(fromObjType: objType)
                // 点文件与 UF_HIDDEN 都算隐藏：Finder 只给前者约定，不给后者置位。
                let isHidden = (flags & AttrBit.ufHidden) != 0 || name.hasPrefix(".")
                result.append(
                    DirEntry(
                        name: name,
                        kind: kind,
                        fileID: fileID,
                        devID: devID,
                        size: size,
                        mtimeNS: mtimeNS,
                        ctimeNS: ctimeNS,
                        flags: isHidden ? 1 : 0
                    )
                )
                cursor += Int(length)
            }
        }
        return result
    }

    private static func timestampNS(_ p: UnsafeRawPointer, at offset: Int) -> Int64 {
        let sec = p.loadUnaligned(fromByteOffset: offset, as: Int64.self)
        let nsec = p.loadUnaligned(fromByteOffset: offset + 8, as: Int64.self)
        return sec * 1_000_000_000 + nsec
    }

    private static func kind(fromObjType raw: UInt32) -> EntryKind {
        switch raw {
        case 1: return .file        // VREG
        case 2: return .directory   // VDIR
        case 5: return .symlink     // VLNK
        default: return .other
        }
    }
}
