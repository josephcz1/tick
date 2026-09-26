import Carbon.HIToolbox
import TickCore

/// One system-wide keyboard shortcut, delivered on the main actor.
///
/// Built on Carbon's `RegisterEventHotKey`, which is still the only public API that can
/// both observe *and consume* a key press while another app is frontmost without asking
/// for Accessibility permission. `NSEvent.addGlobalMonitorForEvents` needs that
/// permission and can only watch, so the key would also reach the frontmost app.
///
/// Registration is best-effort by design. Another app may already own the combo, in
/// which case ``register()`` logs the failure and returns `false`; Tick carries on
/// without the global shortcut rather than failing to launch over a convenience.
///
/// ## Threading
///
/// The C callback runs on the thread that pumps the application event target, which is
/// the main thread, but nothing in its signature says so. It therefore never touches
/// actor state directly: it pulls out the hot key's numeric id, which is `Sendable`, and
/// hops onto the main actor to look the action up in ``registry``.
@MainActor
final class GlobalHotKey {
    /// A key and its modifiers, in Carbon's terms.
    struct Combo: Hashable, Sendable {
        /// A virtual key code, `kVK_*`.
        let keyCode: UInt32

        /// A Carbon modifier mask: `cmdKey`, `optionKey`, `controlKey`, `shiftKey`.
        let modifiers: UInt32

        /// `Control-Option-T`: Tick's Quick Capture. T for Tick, and for task.
        ///
        /// `Control-Option-Space` was the first choice and was rejected: macOS ships it,
        /// enabled by default, as "Select next source in Input menu". Anyone with a second
        /// input source (Pinyin next to US, say) would find the chord switching keyboards
        /// instead of summoning Tick, and the system shortcut wins without
        /// `RegisterEventHotKey` reporting any error.
        ///
        /// `kVK_ANSI_T` is a physical key position, so on a non-QWERTY layout the chord
        /// is the key where QWERTY has T.
        static let quickCapture = Combo(
            keyCode: UInt32(kVK_ANSI_T),
            modifiers: UInt32(controlKey | optionKey)
        )
    }

    /// Live hot keys by id. The callback resolves ids through here, so a key press that
    /// races an ``unregister()`` finds nothing and does nothing.
    private static var registry: [UInt32: @MainActor () -> Void] = [:]

    /// Ids are never reused, so a late callback can never reach a newer hot key.
    private static var nextID: UInt32 = 1

    let combo: Combo
    private let id: UInt32
    private let action: @MainActor () -> Void

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    /// `true` between a successful ``register()`` and the matching ``unregister()``.
    var isRegistered: Bool { hotKeyRef != nil }

    /// - Parameters:
    ///   - combo: The key to claim.
    ///   - action: Runs on the main actor each time the key is pressed.
    init(_ combo: Combo, action: @escaping @MainActor () -> Void) {
        self.combo = combo
        self.action = action
        self.id = Self.nextID
        Self.nextID += 1
    }

    /// Claim the combo system-wide.
    ///
    /// Idempotent. Never throws and never traps: a combo another app already holds is
    /// logged and reported as `false`.
    @discardableResult
    func register() -> Bool {
        guard !isRegistered else { return true }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        // The id rides in the user-data pointer as a plain integer, so the callback needs
        // no pointer to `self` and no retain it would have to balance.
        let userData = UnsafeMutableRawPointer(bitPattern: UInt(id))
        var handler: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyCallback,
            1,
            &eventType,
            userData,
            &handler
        )
        guard installStatus == noErr, let handler else {
            TickLog.app.error("global hot key: installing the event handler failed with OSStatus \(installStatus, privacy: .public)")
            return false
        }

        var hotKey: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            combo.keyCode,
            combo.modifiers,
            EventHotKeyID(signature: tickHotKeySignature, id: id),
            GetApplicationEventTarget(),
            0,
            &hotKey
        )
        guard registerStatus == noErr, let hotKey else {
            RemoveEventHandler(handler)
            TickLog.app.error("global hot key: registering key \(self.combo.keyCode, privacy: .public) with modifiers \(self.combo.modifiers, privacy: .public) failed with OSStatus \(registerStatus, privacy: .public); another app probably owns it")
            return false
        }

        handlerRef = handler
        hotKeyRef = hotKey
        Self.registry[id] = action
        TickLog.app.info("global hot key: registered key \(self.combo.keyCode, privacy: .public) with modifiers \(self.combo.modifiers, privacy: .public)")
        return true
    }

    /// Release the combo so other apps can have it. Idempotent.
    ///
    /// There is no `deinit` doing this for you: a nonisolated `deinit` cannot touch
    /// main-actor state, and the owner releases the key at a well-defined moment anyway.
    func unregister() {
        Self.registry[id] = nil
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }

    /// Run the action registered under `id`, if it is still registered.
    ///
    /// The single entry point from the C callback, and the seam the tests use in place
    /// of a real key press.
    static func fire(id: UInt32) {
        registry[id]?()
    }

    /// The id a press of this hot key arrives with. Exposed for tests.
    var hotKeyID: UInt32 { id }
}

/// Four-character signature every Tick hot key is registered under: `Tick`.
///
/// File scope rather than a static on ``GlobalHotKey`` because the nonisolated C
/// callback reads it too.
private let tickHotKeySignature: OSType = 0x5469_636B

/// The Carbon event handler. A plain function, because a C function pointer cannot
/// capture context.
///
/// Returns `eventNotHandledErr` for anything that is not this handler's own hot key, so
/// the event keeps travelling to any other handler on the application target.
private func hotKeyCallback(
    _ callRef: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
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
    let expected = UInt32(truncatingIfNeeded: UInt(bitPattern: userData))
    guard status == noErr, hotKeyID.signature == tickHotKeySignature, hotKeyID.id == expected else {
        return OSStatus(eventNotHandledErr)
    }

    let id = hotKeyID.id
    _Concurrency.Task { @MainActor in
        GlobalHotKey.fire(id: id)
    }
    return noErr
}
