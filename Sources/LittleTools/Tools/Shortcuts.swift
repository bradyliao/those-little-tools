import SwiftUI
import AppKit
import Carbon
import ApplicationServices
import UniformTypeIdentifiers

// MARK: - Model

/// A global shortcut: search the web for the selected text, or open the
/// items selected in Finder with an app (for example Visual Studio Code).
struct ShortcutBinding: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case webSearch, openInApp }

    var id = UUID()
    var name: String
    /// Optional so shortcuts saved before this existed still load (nil = web search).
    var kind: Kind? = nil
    /// `%s` is replaced by the selected text.
    var urlTemplate: String
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon modifier flags
    var keyLabel: String
    var enabled = true
    /// For `.openInApp`: the app's bundle identifier.
    var appBundleID: String? = nil

    var action: Kind { kind ?? .webSearch }

    var display: String { KeyNames.symbols(carbon: modifiers) + keyLabel }

    static let googleDefault = ShortcutBinding(
        name: "Search Google",
        urlTemplate: "https://www.google.com/search?q=%s",
        keyCode: UInt32(kVK_ANSI_G),
        modifiers: UInt32(cmdKey),
        keyLabel: "G"
    )

    static let vsCodeBundleID = "com.microsoft.VSCode"

    static let vsCodeDefault = ShortcutBinding(
        name: "Open in Visual Studio Code",
        kind: .openInApp,
        urlTemplate: "",
        keyCode: UInt32(kVK_ANSI_V),
        modifiers: UInt32(cmdKey | optionKey | controlKey),
        keyLabel: "V",
        appBundleID: vsCodeBundleID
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
    /// What the last shortcut press did, shown on the Shortcuts page.
    @Published var lastResult: (date: Date, kind: InlineMessage.Kind, text: String)?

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
        // Add the VS Code shortcut once (users who delete it keep it deleted).
        if !UserDefaults.standard.bool(forKey: "shortcuts.addedVSCode") {
            UserDefaults.standard.set(true, forKey: "shortcuts.addedVSCode")
            if !bindings.contains(where: { $0.appBundleID == ShortcutBinding.vsCodeBundleID }) {
                bindings.append(.vsCodeDefault)
                if let d = try? JSONEncoder().encode(bindings) { UserDefaults.standard.set(d, forKey: "shortcuts") }
            }
        }
    }

    func report(_ kind: InlineMessage.Kind, _ text: String) {
        lastResult = (Date(), kind, text)
        if kind == .error || kind == .warning { NSSound.beep() }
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
        switch b.action {
        case .webSearch: search(b)
        case .openInApp: openFinderSelection(b)
        }
    }

    private func search(_ b: ShortcutBinding) {
        checkAccessibility(prompt: false)
        let frontApp = NSWorkspace.shared.frontmostApplication?.localizedName ?? "the front app"
        SelectionGrabber.selectedText { text in
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                if !self.accessibilityTrusted {
                    self.report(.error, "\(b.display) was pressed, but Little Tools isn't allowed to read the selection. Turn it on under Accessibility above (after a rebuild, remove the old entry and add the app again).")
                } else {
                    self.report(.warning, "\(b.display) was pressed, but no selected text was found in \(frontApp).")
                }
                return
            }
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let q = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
            let s = b.urlTemplate.contains("%s") ? b.urlTemplate.replacingOccurrences(of: "%s", with: q) : b.urlTemplate + q
            if let url = URL(string: s) {
                NSWorkspace.shared.open(url) // default browser
                self.report(.success, "\(b.display): searched for “\(text.prefix(60))”.")
            } else {
                self.report(.error, "\(b.display): the web address isn't valid.")
            }
        }
    }

    /// Opens the items selected in Finder (or, with nothing selected, the folder
    /// of the front Finder window) with the shortcut's app.
    private func openFinderSelection(_ b: ShortcutBinding) {
        guard let bundleID = b.appBundleID,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            report(.error, "\(b.display): the app for “\(b.name)” isn't installed. Choose an app on the Shortcuts page.")
            return
        }
        let appName = FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: "")
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else {
            report(.warning, "\(b.display) works in Finder: select a file or folder there first.")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = FinderSelection.read()
            DispatchQueue.main.async {
                switch result {
                case .failure(let message):
                    self.report(.error, "\(b.display): \(message)")
                case .success(let urls):
                    guard !urls.isEmpty else {
                        self.report(.warning, "\(b.display): nothing is selected in Finder.")
                        return
                    }
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config) { _, error in
                        DispatchQueue.main.async {
                            if let error {
                                self.report(.error, "\(b.display): couldn't open in \(appName): \(error.localizedDescription)")
                            } else {
                                let what = urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) items"
                                self.report(.success, "\(b.display): opened \(what) in \(appName).")
                            }
                        }
                    }
                }
            }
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

/// Reads Finder's selection with AppleScript. macOS asks once for permission
/// to control Finder (System Settings › Privacy & Security › Automation).
enum FinderSelection {
    enum Result { case success([URL]), failure(String) }

    static func read() -> Result {
        let source = """
        tell application "Finder"
            set out to ""
            set sel to selection as alias list
            if (count of sel) is 0 then
                try
                    set out to POSIX path of (target of front Finder window as alias)
                end try
            else
                repeat with i in sel
                    set out to out & POSIX path of i & linefeed
                end repeat
            end if
            return out
        end tell
        """
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return .failure("couldn't prepare the Finder script.") }
        let output = script.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            if code == -1743 {
                return .failure("Little Tools isn't allowed to control Finder. Turn it on in System Settings › Privacy & Security › Automation › Little Tools › Finder.")
            }
            return .failure(error[NSAppleScript.errorMessage] as? String ?? "Finder didn't answer (error \(code)).")
        }
        let paths = (output.stringValue ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        return .success(paths.map { URL(fileURLWithPath: $0) })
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
                        if b.action == .openInApp {
                            AppChoiceRow(binding: $b)
                        } else {
                            TextField("Web address", text: $b.urlTemplate,
                                      prompt: Text("Web address, with %s for the selected text"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .font(.callout.monospaced())
                                .accessibilityLabel("Web address for \(b.name)")
                        }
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
                Text("Shortcuts")
            } footer: {
                Text("Search shortcuts: select text in any app and press the shortcut; it opens in your default browser. Open shortcuts: select files or folders in Finder and press the shortcut.")
                    .foregroundStyle(.secondary)
            }

            Section("Last Used") {
                if let r = manager.lastResult {
                    InlineMessage(kind: r.kind, text: r.text)
                    Text(r.date.formatted(date: .omitted, time: .standard))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No shortcut pressed since Little Tools started.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            Menu {
                Button("Open in Visual Studio Code") {
                    var b = ShortcutBinding.vsCodeDefault
                    b.id = UUID()
                    manager.bindings.append(b)
                }
                Button("Open Finder Selection in Another App…") {
                    if let app = AppChoiceRow.chooseApp() {
                        manager.bindings.append(ShortcutBinding(
                            name: "Open in \(app.name)", kind: .openInApp, urlTemplate: "",
                            keyCode: UInt32(kVK_ANSI_O), modifiers: UInt32(cmdKey | optionKey | controlKey),
                            keyLabel: "O", enabled: false, appBundleID: app.bundleID))
                    }
                }
                Divider()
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
            .help("Add a shortcut")
        }
        .onAppear { manager.checkAccessibility(prompt: false) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            manager.checkAccessibility(prompt: false)
        }
    }
}

/// The app an "open" shortcut uses, with a button to pick another.
struct AppChoiceRow: View {
    @Binding var binding: ShortcutBinding

    var body: some View {
        HStack(spacing: 8) {
            if let url = appURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                Text("Opens the Finder selection in \(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))")
                    .font(.callout)
            } else {
                InlineMessage(kind: .warning, text: "App not found (\(binding.appBundleID ?? "none")). Install it or choose another.")
            }
            Spacer()
            Button("Choose App…") {
                if let app = Self.chooseApp() { binding.appBundleID = app.bundleID }
            }
            .controlSize(.small)
        }
    }

    private var appURL: URL? {
        binding.appBundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    }

    static func chooseApp() -> (name: String, bundleID: String)? {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.prompt = "Choose"
        guard p.runModal() == .OK, let url = p.url, let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        return (FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), id)
    }
}
