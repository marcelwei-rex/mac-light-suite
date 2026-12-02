import Foundation
import IndexKit
import QueryKit

/// `ff` 的实现放在库里，方便测试直接调用。
public enum FFRunner {
    public static func defaultIndexPath() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("com.sheva.findfast/index.sqlite").path
    }

    /// - Returns: 0 有命中 / 1 无命中 / 2 索引不可用
    public static func run(args: [String], out: (String) -> Void) -> Int32 {
        var indexPath = defaultIndexPath()
        var limit = 100
        var nulSeparated = false
        var json = false
        var dirsOnly = false
        var phrase: String?
        var days: Int?
        var ext: String?
        var positional: [String] = []

        var bench = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--index":
                i += 1
                if i < args.count { indexPath = args[i] }
            case "-0", "--nul":
                nulSeparated = true
            case "--json":
                json = true
            case "--bench":
                bench = true
            case "--startup":
                bench = false
                guard let store = try? IndexStore(path: indexPath) else {
                    out("索引不可用：\(indexPath)")
                    return 2
                }
                let engine = Engine(store: store, roots: DefaultRoots.make())
                let t0 = Date()
                engine.start()
                while engine.status != .ready, Date().timeIntervalSince(t0) < 8 {
                    usleep(20_000)
                }
                let ms = Date().timeIntervalSince(t0) * 1000
                let hit = engine.search("Package.swift", limit: 1)
                out(String(format: "startup_ms=%.0f fromCache=%@ entries=%d first_query=%@",
                           ms,
                           engine.startedFromCache ? "yes" : "no",
                           engine.indexedCount,
                           hit.first?.path ?? "-"))
                return 0
            case "--dirs-only":
                dirsOnly = true
            case "--phrase":
                i += 1
                if i < args.count { phrase = args[i] }
            case "--limit":
                i += 1
                if i < args.count, let value = Int(args[i]) { limit = value }
            case "-d":
                i += 1
                if i < args.count, let value = Int(args[i]) { days = value }
            case "-e":
                i += 1
                if i < args.count { ext = args[i] }
            case "--help", "-h":
                out(usage)
                return 0
            default:
                positional.append(arg)
            }
            i += 1
        }

        var queryParts: [String] = []
        if let phrase { queryParts.append("\"\(phrase)\"") }
        queryParts.append(contentsOf: positional)
        if let ext { queryParts.append("ext:\(ext)") }
        if let days {
            let cutoff = Int(Date().timeIntervalSince1970) - days * 86_400
            queryParts.append("dm:\(Self.dateString(cutoff))..")
        }
        let query = queryParts.joined(separator: " ")
        var parsed = QueryParser.parse(query)
        if dirsOnly { parsed.dirsOnly = true }

        guard FileManager.default.fileExists(atPath: indexPath) else {
            out("索引不存在：\(indexPath)（先启动一次 寻光）")
            return 2
        }
        do {
            let store = try IndexStore(path: indexPath, readOnly: true)
            let roots = try store.roots()
            let rootMap = Dictionary(uniqueKeysWithValues: roots.map { ($0.id, $0.path) })
            let engine = QueryEngine(store: store, roots: rootMap)
            if bench {
                let buildStart = Date()
                try engine.reload()
                let buildMS = Date().timeIntervalSince(buildStart) * 1000

                let queries = ["report", "a", "config", "图片", "package.json", "test", "README", "z", "文档", "main.swift"]
                var timings: [Double] = []
                for _ in 0..<2 {
                    for q in queries {
                        let start = Date()
                        _ = try engine.search(q, limit: 500)
                        timings.append(Date().timeIntervalSince(start) * 1000)
                    }
                }
                timings.sort()
                let p50 = timings[timings.count / 2]
                let p95 = timings[Int(Double(timings.count) * 0.95)]
                out(String(format: "snapshot_ms=%.0f queries=%d p50_ms=%.1f p95_ms=%.1f max_ms=%.1f",
                           buildMS, timings.count, p50, p95, timings.last ?? 0))
                return 0
            }
            // 普通查询优先 mmap 加载现成 snapshot.bin + 补齐主键尾部增量，避免每次 10 秒全量扫描 SQLite
            let snapshotURL = URL(fileURLWithPath: indexPath)
                .deletingLastPathComponent()
                .appendingPathComponent("snapshot.bin")
            if let mapped = Snapshot.loadMapped(from: snapshotURL) {
                engine.install(mapped, roots: rootMap)
                if mapped.count > 0 {
                    let maxSnapID = UInt64(mapped.record(at: mapped.count - 1).id)
                    if let recent = try? store.entriesAfter(id: maxSnapID) {
                        for (id, lite) in recent {
                            engine.delta.upsert(id, lite)
                        }
                    }
                }
            } else {
                try engine.reload()
            }
            let hits = try engine.search(parsed: parsed, limit: limit)
            guard !hits.isEmpty else { return 1 }
            for hit in hits {
                if json {
                    let payload: [String: Any] = [
                        "path": hit.path,
                        "size": hit.size,
                        "mtime": hit.mtimeSec,
                        "is_dir": hit.kind == .directory,
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
                       let text = String(data: data, encoding: .utf8) {
                        out(text)
                    }
                } else if nulSeparated {
                    out(hit.path + "\u{0}")
                } else {
                    out(hit.path)
                }
            }
            return 0
        } catch {
            out("索引不可用：\(error)")
            return 2
        }
    }

    private static func dateString(_ epoch: Int) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    public static let usage = """
    用法: ff <关键词...> [选项]
      --index <path>   索引库路径
      --limit <n>      最多输出 n 条（默认 100）
      -0, --nul        以 NUL 分隔（配合 xargs -0）
      --json           每行一个 JSON 对象
      --phrase <text>  精确短语
      -e <ext>         限定扩展名
      -d <days>        最近 n 天修改
      --dirs-only      只看目录
    """
}
