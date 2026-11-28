import SwiftUI
import AppKit
import Carbon
import ApplicationServices

// MARK: - Model

/// A global shortcut that searches the web for the selected text.
struct ShortcutBinding: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// `%s` is replaced by the selected text.
    var urlTemplate: String
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon modifier flags
    var keyLabel: String
    var enabled = true

    var display: String { KeyNames.symbols(carbon: modifiers) + keyLabel }

    static let googleDefault = ShortcutBinding(
        name: "Search Google",
        urlTemplate: "https://www.google.com/search?q=%s",
        keyCode: UInt32(kVK_ANSI_G),
        modifiers: UInt32(cmdKey),
        keyLabel: "G"
    )
}

enum KeyNames {
    static func symbols(carbon m: UInt32) -> String {
        var s = ""
        if m & UInt32(controlKey) != 0 { s += "⌃" }
        if m & UInt32(optionKey) != 0 { s += "⌥" }
        if m & UInt32(shiftKey) != 0 { s += "⇧" }
        if m & UInt32(cmdKey) != 0 { s += "⌘" }
        return s
    }

    static func carbon(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }

    static let special: [UInt16: String] = [
        49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    static func label(for event: NSEvent) -> String {
        if let s = special[event.keyCode] { return s }
        return (event.charactersIgnoringModifiers ?? "?").uppercased()
    }
}

final class ShortcutManager: ObservableObject {
    static let shared = ShortcutManager()

    @Published var bindings: [ShortcutBinding] {
        didSet {
            if let d = try? JSONEncoder().encode(bindings) { UserDefaults.standard.set(d, forKey: "shortcuts") }
            registerAll()
        }
    }
    @Published var failed: Set<UUID> = []
    @Published var accessibilityTrusted = AXIsProcessTrusted()

    private var refs: [EventHotKeyRef] = []
    private var idMap: [UInt32: UUID] = [:]
    private var handlerInstalled = false

    private init() {
        if let d = UserDefaults.standard.data(forKey: "shortcuts"),
           let b = try? JSONDecoder().decode([ShortcutBinding].self, from: d) {
            bindings = b
        } else {
            bindings = [.googleDefault]
        }
    }

    func registerAll() {
        installHandler()
        unregisterAll()
        var n: UInt32 = 1
        var bad: Set<UUID> = []
        for b in bindings where b.enabled {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x4C54_4F4C), id: n) // 'LTOL'
            let status = RegisterEventHotKey(b.keyCode, b.modifiers, hkID, GetEventDispatcherTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                idMap[n] = b.id
            } else {
                bad.insert(b.id)
            }
            n += 1
        }
        if bad != failed { failed = bad }
    }

    /// Used while recording a new shortcut so the old one doesn't fire.
    func unregisterAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs = []
        idMap = [:]
    }

    private func installHandler() {
        guard !handlerInstalled else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { ShortcutManager.shared.fire(id) }
            return noErr
        }, 1, &spec, nil, nil)
        handlerInstalled = status == noErr
    }

    private func fire(_ n: UInt32) {
        guard let id = idMap[n], let b = bindings.first(where: { $0.id == id }) else { return }
        run(b)
    }

    func run(_ b: ShortcutBinding) {
        SelectionGrabber.selectedText { text in
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                NSSound.beep()
                return
            }
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let q = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
            let s = b.urlTemplate.contains("%s") ? b.urlTemplate.replacingOccurrences(of: "%s", with: q) : b.urlTemplate + q
            if let url = URL(string: s) { NSWorkspace.shared.open(url) } // default browser
        }
    }

    func checkAccessibility(prompt: Bool) {
        if prompt {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            accessibilityTrusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        } else {
            accessibilityTrusted = AXIsProcessTrusted()
        }
    }
}

/// Gets the text selected in the frontmost app.
enum SelectionGrabber {
    static func selectedText(_ completion: @escaping (String?) -> Void) {
        if let s = viaAccessibility() { completion(s); return }
        viaCopy(completion)
    }

    /// Works in most native apps.
    static func viaAccessibility() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let s = value as? String, !s.isEmpty else { return nil }
        return s
    }

    /// Fallback for browsers and Electron apps: press ⌘C, read, then put the old clipboard back.
    static func viaCopy(_ completion: @escaping (String?) -> Void) {
        let pb = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
        let before = pb.changeCount
        ClipboardStore.shared.suspend(for: 2)
        postCommandC()

        var tries = 0
        func check() {
            tries += 1
            if pb.changeCount != before {
                let text = pb.string(forType: .string)
                pb.clearContents()
                if !saved.isEmpty { pb.writeObjects(saved) }
                completion(text)
            } else if tries < 12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
            } else {
                completion(nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
    }

    static func postCommandC() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(kVK_ANSI_C)
        let down = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

// MARK: - Views

/// Click, then press the new key combination.
struct ShortcutRecorder: View {
    @Binding var binding: ShortcutBinding
    @StateObject private var recording = ViewState<Bool>(false)
    @StateObject private var monitor = ViewState<Any?>(nil)

    var body: some View {
        Button {
            recording.value ? stop() : start()
        } label: {
            Text(recording.value ? "Press keys…" : binding.display)
                .monospaced()
                .frame(minWidth: 90)
        }
        .help(recording.value ? "Press a key combination with ⌘, ⌥ or ⌃. Esc cancels." : "Click to change the shortcut")
        .accessibilityLabel(recording.value ? "Recording shortcut" : "Shortcut \(binding.display). Click to change.")
        .onDisappear { stop() }
    }

    private func start() {
        recording.value = true
        ShortcutManager.shared.unregisterAll()
        monitor.value = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) { stop(); return nil }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // Require ⌘, ⌥ or ⌃ so a plain letter isn't taken over everywhere.
            guard !mods.intersection([.command, .option, .control]).isEmpty else { NSSound.beep(); return nil }
            binding.keyCode = UInt32(event.keyCode)
            binding.modifiers = KeyNames.carbon(from: mods)
            binding.keyLabel = KeyNames.label(for: event)
            stop()
            return nil
        }
    }

    private func stop() {
        if let active = monitor.value { NSEvent.removeMonitor(active) }
        monitor.value = nil
        if recording.value {
            recording.value = false
            ShortcutManager.shared.registerAll()
        }
    }
}

struct ShortcutsView: View {
    @ObservedObject private var manager = ShortcutManager.shared

    private let presets: [(String, String)] = [
        ("Search Google", "https://www.google.com/search?q=%s"),
        ("Translate with Google", "https://translate.google.com/?sl=auto&op=translate&text=%s"),
        ("Search YouTube", "https://www.youtube.com/results?search_query=%s"),
        ("Search Maps", "https://maps.apple.com/?q=%s"),
    ]

    var body: some View {
        Form {
            Section {
                if manager.accessibilityTrusted {
                    LabeledContent("Accessibility") {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Allow Accessibility access").font(.headline)
                        Text("Shortcuts need to read the text you've selected in other apps. Turn on Little Tools in System Settings › Privacy & Security › Accessibility.")
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Open Accessibility Settings") {
                                manager.checkAccessibility(prompt: true)
                                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(u)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Check Again") { manager.checkAccessibility(prompt: false) }
                        }
                    }
                }
            }

            Section {
                ForEach($manager.bindings) { $b in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Toggle("On", isOn: $b.enabled).labelsHidden()
                                .accessibilityLabel("Turn \(b.name) on or off")
                            TextField("Name", text: $b.name, prompt: Text("Name"))
                                .labelsHidden()
                                .textFieldStyle(.plain)
                                .font(.headline)
                                .accessibilityLabel("Shortcut name")
                            Spacer()
                            ShortcutRecorder(binding: $b)
                            Button {
                                manager.bindings.removeAll { $0.id == b.id }
                            } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Delete \(b.name)")
                        }
                        TextField("Web address", text: $b.urlTemplate,
                                  prompt: Text("Web address, with %s for the selected text"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.callout.monospaced())
                            .accessibilityLabel("Web address for \(b.name)")
                        if manager.failed.contains(b.id) {
                            InlineMessage(kind: .warning, text: "\(b.display) is already used by macOS or another app. Choose another shortcut.")
                        } else if b.modifiers == UInt32(cmdKey) && b.keyCode == UInt32(kVK_ANSI_G) {
                            Text("⌘G replaces Find Next in every app while this is on.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Search Selected Text")
            } footer: {
                Text("Select text in any app and press the shortcut. It opens in your default browser.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .toolbar {
            Menu {
                ForEach(presets, id: \.0) { p in
                    Button(p.0) {
                        manager.bindings.append(ShortcutBinding(name: p.0, urlTemplate: p.1,
                                                                keyCode: UInt32(kVK_ANSI_G),
                                                                modifiers: UInt32(cmdKey | optionKey),
                                                                keyLabel: "G", enabled: false))
                    }
                }
            } label: {
                Label("Add Shortcut", systemImage: "plus")
            }
            .help("Add a search shortcut")
        }
        .onAppear { manager.checkAccessibility(prompt: false) }
    }
}
