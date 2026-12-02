import Foundation
import AppKit

/// 用"能列目录"来判定完全磁盘访问权限：TCC 拒绝时 contentsOfDirectory 会抛错。
enum FDAStatus {
    enum State {
        case granted
        case denied
        case unknown
    }

    static func check() -> State {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var sawProtected = false
        for name in ["Library/Mail", "Library/Messages", "Library/Safari"] {
            let url = home.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            sawProtected = true
            if (try? fm.contentsOfDirectory(atPath: url.path)) != nil { return .granted }
        }
        return sawProtected ? .denied : .unknown
    }

    static func openSettings() {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        )
    }
}
