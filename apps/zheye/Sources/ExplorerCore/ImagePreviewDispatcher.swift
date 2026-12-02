import Foundation

/// 外部看图器（掠影）分发与降级回退控制：
/// 1. 未探测到外部看图器：立即触发 onFallback 并返回 false
/// 2. 探测到看图器且启动成功：不触发 onFallback，返回 true
/// 3. 探测到看图器但异步启动失败：在完成回调中触发 onFallback，返回 true
public enum ImagePreviewDispatcher {
    public typealias LaunchHandler = (
        _ imageURL: URL,
        _ viewerAppURL: URL,
        _ completion: @escaping @Sendable (Error?) -> Void
    ) -> Void

    @discardableResult
    public static func open(
        imageURL: URL,
        resolveViewer: () -> URL?,
        launch: LaunchHandler,
        onFallback: @escaping @Sendable () -> Void
    ) -> Bool {
        guard let viewerAppURL = resolveViewer() else {
            onFallback()
            return false
        }
        launch(imageURL, viewerAppURL) { error in
            if error != nil {
                onFallback()
            }
        }
        return true
    }
}
