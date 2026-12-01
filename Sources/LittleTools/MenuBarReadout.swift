import SwiftUI
import Shared

/// Optional values shown next to the menu bar icon (chip temperature, battery %).
@MainActor
final class MenuBarReadout: ObservableObject {
    static let shared = MenuBarReadout()

    @Published var showChipTemp: Bool { didSet { save(); restart() } }
    @Published var showBattery: Bool { didSet { save(); restart() } }
    @Published private(set) var chipCelsius: Double?
    @Published private(set) var batteryPercent: Int?

    private var timer: Timer?

    private init() {
        showChipTemp = UserDefaults.standard.bool(forKey: "readout.chipTemp")
        showBattery = UserDefaults.standard.bool(forKey: "readout.battery")
        restart()
    }

    private func save() {
        UserDefaults.standard.set(showChipTemp, forKey: "readout.chipTemp")
        UserDefaults.standard.set(showBattery, forKey: "readout.battery")
    }

    private func restart() {
        timer?.invalidate()
        timer = nil
        guard showChipTemp || showBattery else { chipCelsius = nil; batteryPercent = nil; return }
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in MenuBarReadout.shared.update() }
        }
    }

    private func update() {
        let wantTemp = showChipTemp, wantBattery = showBattery
        Task.detached(priority: .utility) {
            var chip: Double?
            if wantTemp {
                let chipSensors = Temperatures.read().filter { s in
                    let n = s.name.lowercased()
                    return n.contains("tdie") || n.contains("cpu") || n.contains("soc") || n.contains("pmu")
                }
                chip = chipSensors.map(\.celsius).max()
            }
            let battery = wantBattery ? BatteryReader.read() : nil
            await MainActor.run {
                let r = MenuBarReadout.shared
                if r.chipCelsius != chip { r.chipCelsius = chip }
                let pct = battery?.hasBattery == true ? battery?.percent : nil
                if r.batteryPercent != pct { r.batteryPercent = pct }
            }
        }
    }

    var text: String {
        var parts: [String] = []
        if showChipTemp, let c = chipCelsius {
            parts.append(ThermalMonitor.shared.format(c).replacingOccurrences(of: " ", with: ""))
        }
        if showBattery, let p = batteryPercent { parts.append("\(p)%") }
        return parts.joined(separator: " ")
    }
}

/// The menu bar item's label: the icon, plus the chosen values.
struct MenuBarLabel: View {
    @ObservedObject private var readout = MenuBarReadout.shared

    var body: some View {
        let t = readout.text
        if t.isEmpty {
            Image(systemName: "wrench.and.screwdriver")
                .accessibilityLabel("Little Tools")
        } else {
            Text("\(Image(systemName: "wrench.and.screwdriver")) \(t)")
                .monospacedDigit()
                .accessibilityLabel("Little Tools, \(t)")
        }
    }
}
