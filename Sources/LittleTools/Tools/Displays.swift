import SwiftUI
import AppKit
import IOKit
import CSupport

// MARK: - DDC/CI

/// Talks DDC/CI (the monitor control protocol) to one external display over
/// IOAVService, the way MonitorControl does on Apple Silicon.
final class DDCChannel: @unchecked Sendable {
    private let service: IOAVService
    private let queue = DispatchQueue(label: "local.littletools.ddc")
    static let brightness: UInt8 = 0x10
    static let volume: UInt8 = 0x62

    init(service: IOAVService) { self.service = service }

    /// Reads a VCP feature. Returns (current, max), or nil if the display doesn't answer.
    func read(_ vcp: UInt8) -> (current: Int, max: Int)? {
        queue.sync {
            for _ in 0..<3 {
                var packet: [UInt8] = [0x82, 0x01, vcp, 0]
                packet[3] = Self.checksum(packet[0..<3])
                guard IOAVServiceWriteI2C(service, 0x37, 0x51, &packet, UInt32(packet.count)) == kIOReturnSuccess else {
                    usleep(20_000); continue
                }
                usleep(40_000) // the display needs a moment before replying
                var reply = [UInt8](repeating: 0, count: 11)
                guard IOAVServiceReadI2C(service, 0x37, 0x51, &reply, UInt32(reply.count)) == kIOReturnSuccess else {
                    usleep(20_000); continue
                }
                // 6E 88 02 <result> <vcp> <type> <maxHi> <maxLo> <curHi> <curLo> <chk>
                guard reply[2] == 0x02, reply[3] == 0x00, reply[4] == vcp else { usleep(20_000); continue }
                let max = Int(reply[6]) << 8 | Int(reply[7])
                let cur = Int(reply[8]) << 8 | Int(reply[9])
                if max > 0 { return (cur, max) }
            }
            return nil
        }
    }

    /// Sets a VCP feature. Returns whether the write was accepted.
    @discardableResult
    func write(_ vcp: UInt8, _ value: Int) -> Bool {
        queue.sync {
            var packet: [UInt8] = [0x84, 0x03, vcp, UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF), 0]
            packet[5] = Self.checksum(packet[0..<5])
            // Some displays drop a write now and then; send it twice like MonitorControl.
            var ok = false
            for _ in 0..<2 {
                if IOAVServiceWriteI2C(service, 0x37, 0x51, &packet, UInt32(packet.count)) == kIOReturnSuccess { ok = true }
                usleep(10_000)
            }
            return ok
        }
    }

    /// DDC checksum: XOR of the destination (0x6E), the source (0x51) and the payload.
    private static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        bytes.reduce(UInt8(0x6E ^ 0x51)) { $0 ^ $1 }
    }
}

/// Finds the IOAVService of each external display and pairs it with its
/// CGDirectDisplayID through the vendor, product and serial numbers.
enum DDCServices {
    struct Match {
        let channel: DDCChannel
        let vendor: Int?
        let product: Int?
        let serial: Int?
        let name: String?
    }

    static func all() -> [Match] {
        var out: [Match] = []
        var iterator = io_iterator_t()
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(iterator) }

        // The registry lists each display's framebuffer (with its EDID details) before its AV service.
        var lastAttributes: [String: Any]?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var nameBuf = [CChar](repeating: 0, count: 128)
            IOObjectGetClass(entry, &nameBuf)
            let cls = String(cString: nameBuf)
            if cls == "AppleCLCD2" || cls == "IOMobileFramebufferShim" {
                if let attrs = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any] {
                    lastAttributes = attrs["ProductAttributes"] as? [String: Any]
                }
            } else if cls == "DCPAVServiceProxy" {
                let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String
                guard location == "External", let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry) else { continue }
                let a = lastAttributes
                out.append(Match(channel: DDCChannel(service: service),
                                 vendor: a?["LegacyManufacturerID"] as? Int,
                                 product: a?["ProductID"] as? Int,
                                 serial: a?["SerialNumber"] as? Int,
                                 name: a?["ProductName"] as? String))
                lastAttributes = nil
            }
        }
        return out
    }
}

// MARK: - Model

struct ExternalDisplay: Identifiable {
    let id: CGDirectDisplayID
    let name: String
    /// nil: the display didn't answer DDC, so brightness is dimmed in software.
    let ddc: DDCChannel?
    var maxValue: Int
    /// Monitor speaker volume range, when the display reports one over DDC.
    var volumeMax: Int?
}

/// External display brightness, made to feel like Apple's own controls:
/// 16 steps, the brightness keys act on the display under the pointer, and a
/// level indicator appears on that display.
@MainActor
final class DisplayController: ObservableObject {
    static let shared = DisplayController()
    static let steps = 16.0
    /// With "extra dim" on, the bottom of the slider (0 ..< dimZone) dims in software
    /// below the monitor's own minimum, down to black.
    static let dimZone = 0.2

    @Published var displays: [ExternalDisplay] = []
    /// 0...1 per display, as the slider shows it.
    @Published var brightness: [CGDirectDisplayID: Double] = [:]
    /// 0...1 per display (DDC speakers only).
    @Published var volume: [CGDirectDisplayID: Double] = [:]
    @Published var loading = false

    @Published var keysControlAll: Bool { didSet { UserDefaults.standard.set(keysControlAll, forKey: "display.keysAll") } }
    @Published var volumeKeys: Bool { didSet { UserDefaults.standard.set(volumeKeys, forKey: "display.volumeKeys") } }
    @Published var syncWithBuiltIn: Bool { didSet { UserDefaults.standard.set(syncWithBuiltIn, forKey: "display.sync"); updateSync() } }
    @Published var extraDim: Bool {
        didSet {
            UserDefaults.standard.set(extraDim, forKey: "display.extraDim")
            for d in displays { set(d.id, brightness[d.id] ?? 1) }
        }
    }

    private var pending: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private let ddcQueue = DispatchQueue(label: "local.littletools.displays", qos: .userInitiated)
    private var softDimmed = Set<CGDirectDisplayID>()
    private var syncTimer: Timer?
    private var lastBuiltIn: Double?

    private init() {
        let ud = UserDefaults.standard
        keysControlAll = ud.bool(forKey: "display.keysAll")
        volumeKeys = ud.bool(forKey: "display.volumeKeys")
        syncWithBuiltIn = ud.bool(forKey: "display.sync")
        extraDim = ud.bool(forKey: "display.extraDim")
        refresh()
        CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            if flags.contains(.addFlag) || flags.contains(.removeFlag) {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    DisplayController.shared.refresh()
                }
            }
        }, nil)
        // Software dimming is lost when the Mac sleeps; put it back.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                DisplayController.shared.reapplyAll()
            }
        }
        updateSync()
        MediaKeyTap.shared.start()
    }

    func refresh() {
        loading = true
        let extra = extraDim
        ddcQueue.async {
            let matches = DDCServices.all()
            let ids = Self.externalDisplayIDs()
            var used = Set<Int>()
            var result: [(id: CGDirectDisplayID, ddc: DDCChannel?, max: Int, volMax: Int?, level: Double, vol: Double?)] = []
            for id in ids {
                let v = Int(CGDisplayVendorNumber(id)), p = Int(CGDisplayModelNumber(id)), sn = Int(CGDisplaySerialNumber(id))
                var idx = matches.indices.first { i in
                    !used.contains(i) && matches[i].vendor == v && matches[i].product == p && (matches[i].serial == sn || sn == 0)
                }
                // One external display and one service: pair them even if the IDs differ.
                if idx == nil, ids.count == 1, matches.count == 1 { idx = 0 }
                if let i = idx { used.insert(i) }
                var ddc = idx.map { matches[$0].channel }
                var max = 100
                var level = UserDefaults.standard.object(forKey: "display.level.\(id)") as? Double ?? 1
                var volMax: Int?
                var vol: Double?
                if let c = ddc {
                    if let r = c.read(DDCChannel.brightness) {
                        max = r.max
                        let hw = Double(r.current) / Double(r.max)
                        // Keep a saved extra-dim level if the monitor is at its minimum.
                        if !(extra && hw == 0 && level < Self.dimZone) {
                            level = extra ? Self.dimZone + hw * (1 - Self.dimZone) : hw
                        }
                        if let rv = c.read(DDCChannel.volume) {
                            volMax = rv.max
                            vol = Double(rv.current) / Double(rv.max)
                        }
                    } else {
                        ddc = nil // no answer: dim in software instead
                    }
                }
                result.append((id, ddc, max, volMax, level, vol))
            }
            let scanned = result
            Task { @MainActor in
                let m = DisplayController.shared
                m.displays = scanned.map {
                    ExternalDisplay(id: $0.id, name: Self.name(of: $0.id), ddc: $0.ddc, maxValue: $0.max, volumeMax: $0.volMax)
                }
                m.brightness = Dictionary(uniqueKeysWithValues: scanned.map { ($0.id, $0.level) })
                m.volume = Dictionary(uniqueKeysWithValues: scanned.compactMap { r in r.vol.map { (r.id, $0) } })
                m.loading = false
                m.reapplyAll()
            }
        }
    }

    /// Re-applies software dimming (after waking or reconnecting).
    func reapplyAll() {
        for d in displays where d.ddc == nil || (extraDim && (brightness[d.id] ?? 1) < Self.dimZone) {
            applyGamma(d.id, softwareLevel(d, brightness[d.id] ?? 1))
        }
    }

    /// Sets a display's brightness, 0...1 as the slider shows it. DDC writes are coalesced.
    func set(_ id: CGDirectDisplayID, _ value: Double) {
        let v = min(max(value, 0), 1)
        brightness[id] = v
        UserDefaults.standard.set(v, forKey: "display.level.\(id)")
        guard let d = displays.first(where: { $0.id == id }) else { return }
        if let ddc = d.ddc {
            let hw = extraDim ? max(0, (v - Self.dimZone) / (1 - Self.dimZone)) : v
            pending[id]?.cancel()
            let raw = Int((hw * Double(d.maxValue)).rounded())
            let work = DispatchWorkItem { ddc.write(DDCChannel.brightness, raw) }
            pending[id] = work
            ddcQueue.asyncAfter(deadline: .now() + 0.05, execute: work)
        }
        applyGamma(id, softwareLevel(d, v))
    }

    /// How much to darken the picture in software (1 = not at all).
    private func softwareLevel(_ d: ExternalDisplay, _ v: Double) -> Double {
        if d.ddc != nil {
            return extraDim && v < Self.dimZone ? v / Self.dimZone : 1
        }
        // No DDC: software only. Never fully black unless extra dim is on.
        return extraDim ? v : 0.15 + 0.85 * v
    }

    /// Dims the picture with the display's color table (not the backlight).
    private func applyGamma(_ id: CGDirectDisplayID, _ level: Double) {
        if level >= 0.999 {
            guard softDimmed.contains(id) else { return }
            softDimmed.remove(id)
            // Restores every display's calibration; dim the others again.
            CGDisplayRestoreColorSyncSettings()
            for other in softDimmed {
                if let d = displays.first(where: { $0.id == other }) {
                    let g = Float(softwareLevel(d, brightness[other] ?? 1))
                    CGSetDisplayTransferByFormula(other, 0, g, 1, 0, g, 1, 0, g, 1)
                }
            }
            return
        }
        softDimmed.insert(id)
        let g = Float(level)
        CGSetDisplayTransferByFormula(id, 0, g, 1, 0, g, 1, 0, g, 1)
    }

    func setVolume(_ id: CGDirectDisplayID, _ value: Double) {
        let v = min(max(value, 0), 1)
        volume[id] = v
        guard let d = displays.first(where: { $0.id == id }), let ddc = d.ddc, let maxV = d.volumeMax else { return }
        let raw = Int((v * Double(maxV)).rounded())
        ddcQueue.async { ddc.write(DDCChannel.volume, raw) }
    }

    // MARK: Keys

    enum Key { case brightnessUp, brightnessDown, volumeUp, volumeDown, mute }

    /// Called by the key tap. Returns true when the key was handled (and should not reach macOS).
    func handle(_ key: Key, fine: Bool) -> Bool {
        let step = fine ? 1 / (Self.steps * 4) : 1 / Self.steps
        let underPointer = Self.displayUnderPointer()
        switch key {
        case .brightnessUp, .brightnessDown:
            let delta = key == .brightnessUp ? step : -step
            var targets: [ExternalDisplay]
            if keysControlAll {
                targets = displays
            } else {
                targets = displays.filter { $0.id == underPointer }
            }
            guard !targets.isEmpty else { return false } // built-in display: let macOS handle it
            for d in targets {
                let v = ((brightness[d.id] ?? 1) + delta)
                let snapped = fine ? v : (v * Self.steps).rounded() / Self.steps
                set(d.id, snapped)
                LevelHUD.show(on: d.id, symbol: "sun.max.fill", level: brightness[d.id] ?? 0)
            }
            // "All displays": the built-in display still gets the key from macOS.
            return !(keysControlAll && CGDisplayIsBuiltin(underPointer) != 0)
        case .volumeUp, .volumeDown, .mute:
            guard volumeKeys, let d = displays.first(where: { $0.id == underPointer && $0.volumeMax != nil }) else { return false }
            var v = volume[d.id] ?? 0.5
            if key == .mute { v = v > 0 ? 0 : 0.5 } else { v += key == .volumeUp ? step : -step }
            setVolume(d.id, fine ? v : (v * Self.steps).rounded() / Self.steps)
            let now = volume[d.id] ?? 0
            LevelHUD.show(on: d.id, symbol: now == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", level: now)
            return true
        }
    }

    /// Same decision as `handle`, without acting (for key-up events).
    func wouldHandle(_ key: Key) -> Bool {
        let under = Self.displayUnderPointer()
        switch key {
        case .brightnessUp, .brightnessDown:
            if keysControlAll { return !displays.isEmpty && CGDisplayIsBuiltin(under) == 0 }
            return displays.contains { $0.id == under }
        default:
            return volumeKeys && displays.contains { $0.id == under && $0.volumeMax != nil }
        }
    }

    static func displayUnderPointer() -> CGDirectDisplayID {
        let p = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
        return screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
    }

    // MARK: Sync with the built-in display

    private func updateSync() {
        syncTimer?.invalidate()
        syncTimer = nil
        lastBuiltIn = nil
        guard syncWithBuiltIn else { return }
        syncTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in DisplayController.shared.syncTick() }
        }
    }

    private func syncTick() {
        guard let b = BuiltInBrightness.read() else { return }
        if let last = lastBuiltIn, abs(last - b) < 0.01 { return }
        lastBuiltIn = b
        // Map the built-in level onto the hardware part of the slider.
        let v = extraDim ? Self.dimZone + b * (1 - Self.dimZone) : b
        for d in displays { set(d.id, v) }
    }

    nonisolated static func externalDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
    }

    static func name(of id: CGDirectDisplayID) -> String {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id
        }
        return screen?.localizedName ?? "Display \(id)"
    }
}

/// The built-in display's brightness, read with the private DisplayServices framework
/// (what MonitorControl uses for syncing).
enum BuiltInBrightness {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private static let get: GetFn? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let sym = dlsym(h, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(sym, to: GetFn.self)
    }()

    static func read() -> Double? {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        guard let builtIn = ids.first(where: { CGDisplayIsBuiltin($0) != 0 }), let get else { return nil }
        var value: Float = 0
        return get(builtIn, &value) == 0 ? Double(value) : nil
    }
}

// MARK: - Level indicator

/// A small rounded panel with an icon and 16 segments, shown on one display
/// for a moment, like the system's brightness and volume indicator.
@MainActor
enum LevelHUD {
    private static var panels: [CGDirectDisplayID: NSPanel] = [:]
    private static var hideWork: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private final class Model: ObservableObject {
        @Published var symbol = "sun.max.fill"
        @Published var level = 0.0
    }
    private static var models: [CGDirectDisplayID: Model] = [:]

    static func show(on id: CGDirectDisplayID, symbol: String, level: Double) {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id
        }) else { return }
        let model = models[id] ?? Model()
        models[id] = model
        model.symbol = symbol
        model.level = level
        let panel = panels[id] ?? makePanel(model)
        panels[id] = panel
        let size = NSSize(width: 200, height: 200)
        let f = screen.visibleFrame
        panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.minY + f.height * 0.18, width: size.width, height: size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hideWork[id]?.cancel()
        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.4
                panel.animator().alphaValue = 0
            }, completionHandler: { panel.orderOut(nil) })
        }
        hideWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    private static func makePanel(_ model: Model) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: HUDView(model: model))
        return panel
    }

    private struct HUDView: View {
        @ObservedObject var model: Model
        var body: some View {
            VStack(spacing: 18) {
                Image(systemName: model.symbol)
                    .font(.system(size: 64, weight: .regular))
                    .foregroundStyle(.secondary)
                HStack(spacing: 2) {
                    ForEach(0..<16, id: \.self) { i in
                        Rectangle()
                            .fill(Double(i) < (model.level * 16).rounded() ? Color.primary.opacity(0.85) : Color.primary.opacity(0.15))
                            .frame(width: 7, height: 7)
                    }
                }
            }
            .frame(width: 200, height: 200)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

// MARK: - Views

struct DisplaysView: View {
    @ObservedObject private var model = DisplayController.shared
    @ObservedObject private var keys = MediaKeyTap.shared

    var body: some View {
        Form {
            if model.displays.isEmpty {
                Section {
                    if model.loading {
                        HStack { ProgressView().controlSize(.small); Text("Looking for displays…") }
                    } else {
                        EmptyState(symbol: "display", title: "No External Display",
                                   message: "Connect a monitor, TV or projector to change its brightness here. Use the keys or Control Center for the built-in display.") {
                            Button("Look Again") { model.refresh() }
                        }
                    }
                }
            }
            ForEach(model.displays) { d in
                Section {
                    BrightnessSlider(display: d)
                    if d.volumeMax != nil { VolumeSlider(display: d) }
                    if d.ddc == nil {
                        InlineMessage(kind: .info, text: "This screen doesn't accept brightness commands (DDC), so Little Tools darkens the picture instead. Many TVs, projectors and docks work this way. If it's a monitor, turn on DDC/CI in its own menu.")
                    }
                } header: {
                    Text(d.name)
                }
            }
            Section {
                Toggle("Extra dim below the minimum", isOn: $model.extraDim)
                Toggle("Brightness keys control all displays", isOn: $model.keysControlAll)
                Toggle("Volume keys control the monitor's speakers", isOn: $model.volumeKeys)
                Toggle("Sync with the built-in display", isOn: $model.syncWithBuiltIn)
                if !keys.active {
                    InlineMessage(kind: .warning, text: keys.trusted
                        ? "Couldn't watch the brightness keys. In System Settings › Privacy & Security › Accessibility, turn Little Tools off and on again."
                        : "The brightness keys need Accessibility. Turn it on in Settings › Permissions.")
                }
            } header: {
                Text("Options")
            } footer: {
                Text("The brightness keys change the display under the pointer. Hold ⌥⇧ for finer steps. Extra dim continues past the monitor's lowest setting, down to black.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .toolbar {
            Button { model.refresh() } label: { Label("Look Again", systemImage: "arrow.clockwise") }
                .help("Look for displays again")
        }
        .onAppear { keys.start() }
    }
}

/// Sun icons on both ends, percentage on the right.
struct BrightnessSlider: View {
    let display: ExternalDisplay
    @ObservedObject private var model = DisplayController.shared

    var body: some View {
        let value = model.brightness[display.id] ?? 1
        HStack(spacing: 10) {
            Image(systemName: "sun.min").foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: { model.set(display.id, $0) }), in: 0...1)
                .accessibilityLabel("\(display.name) brightness")
                .accessibilityValue("\(Int(value * 100)) percent")
                .labelsHidden()
                .frame(maxWidth: .infinity)
            Image(systemName: "sun.max").foregroundStyle(.secondary).accessibilityHidden(true)
            Text("\(Int((value * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

struct VolumeSlider: View {
    let display: ExternalDisplay
    @ObservedObject private var model = DisplayController.shared

    var body: some View {
        let value = model.volume[display.id] ?? 0
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: { model.setVolume(display.id, $0) }), in: 0...1)
                .accessibilityLabel("\(display.name) speaker volume")
                .labelsHidden()
                .frame(maxWidth: .infinity)
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).accessibilityHidden(true)
            Text("\(Int((value * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

struct DisplaysCompact: View {
    @ObservedObject private var model = DisplayController.shared

    var body: some View {
        if model.displays.isEmpty {
            Text(model.loading ? "Looking for displays…" : "No external display.")
                .foregroundStyle(.secondary).font(.callout)
        }
        ForEach(model.displays) { d in
            VStack(alignment: .leading, spacing: 2) {
                if model.displays.count > 1 { Text(d.name).font(.caption).foregroundStyle(.secondary) }
                BrightnessSlider(display: d).controlSize(.small)
            }
        }
    }
}
