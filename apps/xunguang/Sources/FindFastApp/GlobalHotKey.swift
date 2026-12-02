import Foundation
import Carbon.HIToolbox

/// 全局热键。用 Carbon 的 RegisterEventHotKey：不需要辅助功能权限，
/// 也不会像全局 NSEvent 监听那样吞掉别的应用的按键。
public final class GlobalHotKey {
    // 只在主线程访问；标注 unsafe 以通过 Swift 6 的全局可变状态检查。
    nonisolated(unsafe) private static var registry: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var nextID: UInt32 = 1
    nonisolated(unsafe) private static var handlerInstalled = false
    private static let lock = NSLock()
    private static let signature: OSType = 0x46464B59 // 'FFKY'

    private var ref: EventHotKeyRef?
    private let id: UInt32
    public private(set) var registered = false

    public init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        Self.installHandlerIfNeeded()
        Self.lock.lock()
        id = Self.nextID
        Self.nextID += 1
        Self.registry[id] = action
        Self.lock.unlock()

        var hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            Self.lock.lock()
            Self.registry.removeValue(forKey: id)
            Self.lock.unlock()
            return nil
        }
        self.ref = ref
        registered = true
        hotKeyID.id = id
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.lock.lock()
        Self.registry.removeValue(forKey: id)
        Self.lock.unlock()
    }

    private static func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == GlobalHotKey.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                GlobalHotKey.lock.lock()
                let action = GlobalHotKey.registry[hotKeyID.id]
                GlobalHotKey.lock.unlock()
                guard let action else {
                    return OSStatus(eventNotHandledErr)
                }
                DispatchQueue.main.async { action() }
                return noErr
            },
            1,
            &spec,
            nil,
            nil
        )
    }
}
