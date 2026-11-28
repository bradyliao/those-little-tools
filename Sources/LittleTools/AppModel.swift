import SwiftUI
import AppKit

/// Every tool in the sidebar.
enum ToolID: String, CaseIterable, Identifiable, Codable {
    case menuBar, fileNames, thermals, battery, displays, clipboard, dotClean, network, disk, shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .menuBar: return "Menu Bar"
        case .fileNames: return "File Names"
        case .thermals: return "Temps & Fans"
        case .battery: return "Battery"
        case .displays: return "Displays"
        case .clipboard: return "Clipboard"
        case .dotClean: return "Clean Drives"
        case .network: return "Speed Test"
        case .disk: return "Disk Space"
        case .shortcuts: return "Shortcuts"
        }
    }

    var symbol: String {
        switch self {
        case .menuBar: return "menubar.rectangle"
        case .fileNames: return "textformat"
        case .thermals: return "thermometer.medium"
        case .battery: return "battery.100"
        case .displays: return "sun.max"
        case .clipboard: return "doc.on.clipboard"
        case .dotClean: return "externaldrive"
        case .network: return "speedometer"
        case .disk: return "chart.pie"
        case .shortcuts: return "command"
        }
    }

    /// Tools that have a compact view for the menu bar popup.
    var canShowInMenuBar: Bool {
        switch self {
        case .menuBar, .fileNames, .shortcuts: return false
        default: return true
        }
    }
}

/// App-wide preferences, saved in UserDefaults.
///
/// Every setter does nothing when the value is unchanged. SwiftUI (macOS 27) writes
/// bindings such as the sidebar selection back on every update; publishing those
/// no-op writes re-rendered the whole app and its main menu in an endless loop
/// (the app hung at launch).
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    private var _sidebarOrder: [ToolID]
    private var _hiddenTools: Set<ToolID>
    private var _menuBarTools: [ToolID]
    private var _showDockIcon: Bool
    private var _selection: ToolID?

    /// Sidebar order. The Menu Bar manager always comes first.
    var sidebarOrder: [ToolID] {
        get { _sidebarOrder }
        set { if update(&_sidebarOrder, newValue) { save(newValue, "sidebarOrder") } }
    }
    var hiddenTools: Set<ToolID> {
        get { _hiddenTools }
        set { if update(&_hiddenTools, newValue) { save(Array(newValue), "hiddenTools") } }
    }
    /// Tools shown in the menu bar popup, in order.
    var menuBarTools: [ToolID] {
        get { _menuBarTools }
        set { if update(&_menuBarTools, newValue) { save(newValue, "menuBarTools") } }
    }
    /// Stored under "showMenuBarIcon"; the App scene reads the same key with @AppStorage.
    var showMenuBarIcon: Bool {
        get { defaults.object(forKey: Self.menuBarIconKey) as? Bool ?? true }
        set {
            guard newValue != showMenuBarIcon else { return }
            objectWillChange.send()
            defaults.set(newValue, forKey: Self.menuBarIconKey)
        }
    }
    static let menuBarIconKey = "showMenuBarIcon"
    var showDockIcon: Bool {
        get { _showDockIcon }
        set {
            if update(&_showDockIcon, newValue) {
                defaults.set(newValue, forKey: "showDockIcon")
                applyDockPolicy()
            }
        }
    }
    var selection: ToolID? {
        get { _selection }
        set { if update(&_selection, newValue), let t = newValue { defaults.set(t.rawValue, forKey: "selectedTool") } }
    }

    private init() {
        func load<T: Decodable>(_ key: String) -> T? {
            guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(T.self, from: d)
        }
        var order: [ToolID] = load("sidebarOrder") ?? ToolID.allCases
        // Add tools introduced after the order was saved.
        for t in ToolID.allCases where !order.contains(t) { order.append(t) }
        order.removeAll { $0 == .menuBar }
        _sidebarOrder = [.menuBar] + order
        _hiddenTools = Set(load("hiddenTools") ?? [ToolID]())
        _menuBarTools = load("menuBarTools") ?? [.clipboard, .network]
        let ud = UserDefaults.standard
        _showDockIcon = ud.object(forKey: "showDockIcon") as? Bool ?? true
        _selection = ud.string(forKey: "selectedTool").flatMap(ToolID.init(rawValue:)) ?? .menuBar
    }

    var visibleSidebarTools: [ToolID] {
        sidebarOrder.filter { $0 == .menuBar || !hiddenTools.contains($0) }
    }

    func select(_ tool: ToolID) {
        selection = tool
    }

    func applyDockPolicy() {
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
    }

    /// Stores and publishes only a real change. Returns whether it changed.
    private func update<T: Equatable>(_ storage: inout T, _ value: T) -> Bool {
        guard storage != value else { return false }
        objectWillChange.send()
        storage = value
        return true
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let d = try? JSONEncoder().encode(value) { defaults.set(d, forKey: key) }
    }
}

/// Where the app keeps its own files.
enum AppPaths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Little Tools", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Formatting helpers.
enum Fmt {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func bitsPerSecond(_ bps: Double) -> String {
        if bps >= 1_000_000_000 { return String(format: "%.2f Gbps", bps / 1_000_000_000) }
        if bps >= 1_000_000 { return String(format: "%.1f Mbps", bps / 1_000_000) }
        return String(format: "%.0f kbps", bps / 1_000)
    }
}

/// Per-view state, used instead of SwiftUI's `@State`.
/// In newer SDKs `@State` is a macro whose plugin ships only with Xcode, so it
/// doesn't build with just the Command Line Tools. Use it with `@StateObject`:
///     @StateObject private var query = ViewState<String>("")
///     TextField("Search", text: $query.value)
final class ViewState<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}
