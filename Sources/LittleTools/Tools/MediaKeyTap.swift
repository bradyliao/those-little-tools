import AppKit
import ApplicationServices

/// Catches the brightness and volume keys (NX_SYSDEFINED events) so they can act
/// on external displays. Keys meant for the built-in display pass through to macOS.
/// Needs Accessibility; retries when the permission is turned on.
@MainActor
final class MediaKeyTap: ObservableObject {
    static let shared = MediaKeyTap()

    @Published private(set) var active = false
    /// Accessibility is on (if `active` is still false, the tap itself failed).
    @Published private(set) var trusted = AXIsProcessTrusted()
    private var tap: CFMachPort?
    private var retry: Timer?

    // NX_KEYTYPE_* from IOKit/hidsystem/ev_keymap.h
    private static let soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7

    func start() {
        guard tap == nil else { return }
        trusted = AXIsProcessTrusted()
        func retryLater() {
            active = false
            if retry == nil {
                retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
                    Task { @MainActor in MediaKeyTap.shared.start() }
                }
            }
        }
        guard trusted else { retryLater(); return }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                Task { @MainActor in MediaKeyTap.shared.reenable() }
                return Unmanaged.passUnretained(event)
            }
            return MediaKeyTap.handle(event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: nil) else { retryLater(); return }
        retry?.invalidate()
        retry = nil
        tap = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        active = true
    }

    private func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Runs on the main thread (the tap's run loop). Returns true to swallow the event.
    nonisolated private static func handle(_ event: CGEvent) -> Bool {
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return false }
        let code = (ns.data1 & 0xFFFF0000) >> 16
        let isDown = ((ns.data1 & 0xFF00) >> 8) == 0x0A
        let key: DisplayController.Key
        switch code {
        case brightnessUp: key = .brightnessUp
        case brightnessDown: key = .brightnessDown
        case soundUp: key = .volumeUp
        case soundDown: key = .volumeDown
        case mute: key = .mute
        default: return false
        }
        let fine = ns.modifierFlags.contains(.option) && ns.modifierFlags.contains(.shift)
        return MainActor.assumeIsolated {
            let c = DisplayController.shared
            // Decide on key-down; swallow the matching key-up the same way.
            if !isDown { return c.wouldHandle(key) }
            return c.handle(key, fine: fine)
        }
    }
}
