import Carbon.HIToolbox

/// Registers any number of system-wide hotkeys via Carbon, which doesn't require Accessibility permission.
/// Each registration is addressed by a stable string `id` (e.g. `"launcher.toggle"` or a command ID).
final class HotKeyManager {
    private struct Registration {
        let numericID: UInt32
        let hotKey: HotKey
        let ref: EventHotKeyRef
        let handler: () -> Void
    }

    private static let signature = OSType(0x414E_5920) // 'ANY '

    private var registrations: [String: Registration] = [:]
    private var idByNumericID: [UInt32: String] = [:]
    private var nextNumericID: UInt32 = 1
    private var handlerRef: EventHandlerRef?

    init() {}

    isolated deinit {
        unregisterAll()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }

    /// Registers or replaces the global hotkey for `id`. Returns false when macOS rejects it (typically already taken).
    @discardableResult
    func register(id: String, hotKey: HotKey, handler: @escaping () -> Void) -> Bool {
        unregister(id: id)
        installHandlerIfNeeded()

        let numericID = nextNumericID
        nextNumericID &+= 1
        if nextNumericID == 0 { nextNumericID = 1 }

        let eventHotKeyID = EventHotKeyID(signature: Self.signature, id: numericID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            hotKey.keyCode,
            hotKey.carbonModifiers,
            eventHotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            RuntimeLog.record("hotkey.register", .failed, component: id, code: Int(status))
            return false
        }
        RuntimeLog.record("hotkey.register", component: id)

        registrations[id] = Registration(numericID: numericID, hotKey: hotKey, ref: ref, handler: handler)
        idByNumericID[numericID] = id
        return true
    }

    func unregister(id: String) {
        guard let existing = registrations.removeValue(forKey: id) else { return }
        idByNumericID.removeValue(forKey: existing.numericID)
        UnregisterEventHotKey(existing.ref)
    }

    func unregisterAll() {
        for registration in registrations.values {
            UnregisterEventHotKey(registration.ref)
        }
        registrations.removeAll()
        idByNumericID.removeAll()
    }

    func registeredHotKey(for id: String) -> HotKey? {
        registrations[id]?.hotKey
    }

    fileprivate func handlePress(numericID: UInt32) {
        guard let id = idByNumericID[numericID], let registration = registrations[id] else { return }
        registration.handler()
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyEventHandler,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
        if status != noErr { RuntimeLog.record("hotkey.handler", .failed, code: Int(status)) }
    }
}

private nonisolated func hotKeyEventHandler(
    _ next: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData, let event else { return OSStatus(eventNotHandledErr) }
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
    guard status == noErr else { return status }

    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    let numericID = hotKeyID.id
    MainActor.assumeIsolated {
        manager.handlePress(numericID: numericID)
    }
    return noErr
}
