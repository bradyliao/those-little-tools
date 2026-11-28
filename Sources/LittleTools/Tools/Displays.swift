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
}

@MainActor
final class DisplayController: ObservableObject {
    static let shared = DisplayController()

    @Published var displays: [ExternalDisplay] = []
    /// 0...1 per display.
    @Published var brightness: [CGDirectDisplayID: Double] = [:]
    @Published var loading = false

    private var pending: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private let ddcQueue = DispatchQueue(label: "local.littletools.displays", qos: .userInitiated)

    private init() {
        refresh()
        CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            if flags.contains(.addFlag) || flags.contains(.removeFlag) {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    DisplayController.shared.refresh()
                }
            }
        }, nil)
    }

    func refresh() {
        loading = true
        ddcQueue.async {
            let matches = DDCServices.all()
            let ids = Self.externalDisplayIDs()
            var used = Set<Int>()
            var found: [(CGDirectDisplayID, DDCChannel?)] = []
            for id in ids {
                let v = Int(CGDisplayVendorNumber(id)), p = Int(CGDisplayModelNumber(id)), s = Int(CGDisplaySerialNumber(id))
                var idx = matches.indices.first { i in
                    !used.contains(i) && matches[i].vendor == v && matches[i].product == p && (matches[i].serial == s || s == 0)
                }
                // One external display and one service: pair them even if the IDs differ.
                if idx == nil, ids.count == 1, matches.count == 1 { idx = 0 }
                if let i = idx { used.insert(i) }
                found.append((id, idx.map { matches[$0].channel }))
            }
            var result: [(id: CGDirectDisplayID, ddc: DDCChannel?, max: Int)] = []
            var levels: [CGDirectDisplayID: Double] = [:]
            for (id, channel) in found {
                var max = 100
                var level = 1.0
                var ddc = channel
                if let c = channel {
                    if let r = c.read(DDCChannel.brightness) {
                        max = r.max
                        level = Double(r.current) / Double(r.max)
                    } else {
                        ddc = nil // no answer: fall back to software dimming
                    }
                }
                if ddc == nil { level = UserDefaults.standard.object(forKey: "display.soft.\(id)") as? Double ?? 1 }
                result.append((id, ddc, max))
                levels[id] = level
            }
            let scanned = result
            let scannedLevels = levels
            Task { @MainActor in
                let m = DisplayController.shared
                let levels = scannedLevels
                let result = scanned.map { ExternalDisplay(id: $0.id, name: Self.name(of: $0.id), ddc: $0.ddc, maxValue: $0.max) }
                m.displays = result
                m.brightness = levels
                m.loading = false
                for d in result where d.ddc == nil { m.applySoftware(d.id, levels[d.id] ?? 1) }
            }
        }
    }

    /// Called continuously while a slider moves; DDC writes are coalesced.
    func set(_ id: CGDirectDisplayID, _ value: Double) {
        let v = min(max(value, 0), 1)
        brightness[id] = v
        guard let d = displays.first(where: { $0.id == id }) else { return }
        if let ddc = d.ddc {
            pending[id]?.cancel()
            let raw = Int((v * Double(d.maxValue)).rounded())
            let work = DispatchWorkItem { ddc.write(DDCChannel.brightness, raw) }
            pending[id] = work
            ddcQueue.asyncAfter(deadline: .now() + 0.05, execute: work)
        } else {
            applySoftware(id, v)
            UserDefaults.standard.set(v, forKey: "display.soft.\(id)")
        }
    }

    /// Dims the picture with the display's color table (not the backlight).
    /// Kept above 15% so the screen never goes black.
    private func applySoftware(_ id: CGDirectDisplayID, _ v: Double) {
        let g = Float(0.15 + 0.85 * v)
        CGSetDisplayTransferByFormula(id, 0, g, 1, 0, g, 1, 0, g, 1)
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

// MARK: - Views

struct DisplaysView: View {
    @ObservedObject private var model = DisplayController.shared

    var body: some View {
        Form {
            if model.displays.isEmpty {
                Section {
                    if model.loading {
                        HStack { ProgressView().controlSize(.small); Text("Looking for displays…") }
                    } else {
                        EmptyState(symbol: "display", title: "No External Display",
                                   message: "Connect a monitor to change its brightness here. Use the keys or Control Center for the built-in display.") {
                            Button("Look Again") { model.refresh() }
                        }
                    }
                }
            }
            ForEach(model.displays) { d in
                Section {
                    BrightnessSlider(display: d)
                    if d.ddc == nil {
                        InlineMessage(kind: .info, text: "This display didn't answer DDC, so Little Tools darkens the picture instead of the backlight. Turn on DDC/CI in the monitor's own menu, or connect it with USB-C or DisplayPort (the HDMI port on some Macs doesn't pass DDC).")
                    }
                } header: {
                    Text(d.name)
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            Button { model.refresh() } label: { Label("Look Again", systemImage: "arrow.clockwise") }
                .help("Look for displays again")
        }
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
                .frame(maxWidth: .infinity)
            Image(systemName: "sun.max").foregroundStyle(.secondary).accessibilityHidden(true)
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
