import Carbon.HIToolbox
import Foundation

/// System-wide keyboard shortcuts (Carbon hot keys need no Accessibility permission).
@MainActor
final class HotKeyManager {
    private final class WeakBox: @unchecked Sendable {
        weak var owner: HotKeyManager?
        init(_ owner: HotKeyManager) { self.owner = owner }
    }

    /// Holds Carbon hotkey resources cleanly so teardown in `deinit` needs no MainActor hop.
    private final class HandleStorage: @unchecked Sendable {
        var refs: [UInt32: EventHotKeyRef] = [:]
        var eventHandler: EventHandlerRef?
        var callbackToken: UInt?

        deinit {
            if let callbackToken {
                HotKeyManager.unregisterToken(callbackToken)
            }
            refs.values.forEach { UnregisterEventHotKey($0) }
            if let eventHandler { RemoveEventHandler(eventHandler) }
        }
    }

    private nonisolated static let registryLock = NSLock()
    private nonisolated(unsafe) static var registry: [UInt: WeakBox] = [:]
    private nonisolated(unsafe) static var nextToken: UInt = 1

    private var handlers: [UInt32: () -> Void] = [:]
    private let storage = HandleStorage()
    private static let signature: OSType = 0x4850_4C54 // "HPLT"

    func register(id: UInt32, keyCode: Int, modifiers: Int, handler: @escaping () -> Void) {
        installHandlerIfNeeded()
        if let existing = storage.refs.removeValue(forKey: id) {
            UnregisterEventHotKey(existing)
        }
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            Diagnostics.log.error("Hot key \(id, privacy: .public) unavailable (\(status, privacy: .public)); another app may own it.")
            return
        }
        storage.refs[id] = ref
        handlers[id] = handler
    }

    func unregisterAll() {
        storage.refs.values.forEach { UnregisterEventHotKey($0) }
        storage.refs.removeAll()
        handlers.removeAll()
    }

    private func fire(_ id: UInt32) {
        handlers[id]?()
    }

    private nonisolated static func unregisterToken(_ token: UInt) {
        registryLock.withLock {
            _ = registry.removeValue(forKey: token)
        }
    }

    private nonisolated static func lookupManager(for token: UInt) -> HotKeyManager? {
        registryLock.withLock { registry[token]?.owner }
    }

    private nonisolated static func dispatch(token: UInt, id: UInt32) {
        let manager = lookupManager(for: token)
        Task { @MainActor in
            manager?.fire(id)
        }
    }

    private func installHandlerIfNeeded() {
        guard storage.eventHandler == nil else { return }
        let token = Self.registryLock.withLock { () -> UInt in
            let assigned = Self.nextToken
            Self.nextToken &+= 1
            Self.registry[assigned] = WeakBox(self)
            return assigned
        }
        storage.callbackToken = token

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var installedHandler: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let paramStatus = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            guard paramStatus == noErr else { return paramStatus }
            guard hotKeyID.signature == HotKeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let tokenValue = UInt(bitPattern: userData)
            let keyID = hotKeyID.id
            HotKeyManager.dispatch(token: tokenValue, id: keyID)
            return noErr
        }, 1, &spec, UnsafeMutableRawPointer(bitPattern: token), &installedHandler)

        if status == noErr {
            storage.eventHandler = installedHandler
        } else {
            Diagnostics.log.error("InstallEventHandler failed (\(status, privacy: .public))")
            Self.unregisterToken(token)
            storage.callbackToken = nil
            storage.eventHandler = nil
        }
    }
}

struct HotKey: Sendable {
    let id: UInt32
    let keyCode: Int
    let display: String
    let description: String

    static let modifiers = controlKey | optionKey

    // ⌃⌥Space is avoided on purpose: macOS uses it for "next input source".
    static let toggleTracking = HotKey(id: 1, keyCode: kVK_ANSI_T, display: "⌃⌥T", description: "Pause / resume head tracking")
    static let scrollMode = HotKey(id: 2, keyCode: kVK_ANSI_S, display: "⌃⌥S", description: "Toggle scroll mode")
    static let recenter = HotKey(id: 3, keyCode: kVK_ANSI_C, display: "⌃⌥C", description: "Recenter cursor on screen")
    static let drag = HotKey(id: 4, keyCode: kVK_ANSI_D, display: "⌃⌥D", description: "Start / drop a drag")
    static let rightClick = HotKey(id: 5, keyCode: kVK_ANSI_R, display: "⌃⌥R", description: "Right-click at cursor")

    static let menu = HotKey(id: 6, keyCode: kVK_ANSI_M, display: "⌃⌥M", description: "Open / close the radial menu")
    static let all = [toggleTracking, scrollMode, recenter, drag, rightClick, menu]
}
