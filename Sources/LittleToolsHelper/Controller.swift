import Foundation
import Shared

/// Runs as root. Owns the charging state and manual fan speeds.
/// All methods run on `queue`.
final class Controller {
    let queue = DispatchQueue(label: "littletools.helper")
    private(set) var config = HelperConfig()
    private var discharging = false
    private var topUpActive = false
    private var lastTick = Date()
    private var lastError: String?
    private var boosting = false
    private var boostStarted = Date.distantPast

    // MARK: Config

    func loadConfig() {
        guard let data = FileManager.default.contents(atPath: HelperInfo.configPath),
              let c = try? JSONDecoder().decode(HelperConfig.self, from: data) else { return }
        config = c
    }

    private func saveConfig() {
        let url = URL(fileURLWithPath: HelperInfo.configPath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(config) { try? data.write(to: url, options: .atomic) }
    }

    // MARK: Requests

    func handle(_ data: Data) -> Data {
        let response: HelperResponse
        if let req = try? JSONDecoder().decode(HelperRequest.self, from: data) {
            response = handle(req)
        } else {
            response = HelperResponse(ok: false, message: "Bad request")
        }
        return (try? JSONEncoder().encode(response)) ?? Data("{\"ok\":false}".utf8)
    }

    private func handle(_ req: HelperRequest) -> HelperResponse {
        switch req.cmd {
        case .status:
            break
        case .setBattery:
            guard var b = req.battery else { return HelperResponse(ok: false, message: "Missing battery settings") }
            b.maxPercent = min(100, max(20, b.maxPercent))
            b.minPercent = min(b.maxPercent - 5, max(5, b.minPercent))
            config.battery = b
            if !b.dischargeOnAC && discharging { discharging = false; setAdapter(enabled: true) }
            saveConfig()
            tickBattery()
        case .topUpNow:
            topUpActive = true
            tickBattery()
        case .cancelTopUp:
            topUpActive = false
            tickBattery()
        case .setFan:
            guard let fan = req.fan, let rpm = req.rpm else { return HelperResponse(ok: false, message: "Missing fan or rpm") }
            if let err = setFanManual(fan, rpm: rpm) { return HelperResponse(ok: false, message: err, status: status()) }
            config.manualFans[String(fan)] = rpm
            config.fanMode = nil // custom speeds
            boosting = false
            saveConfig()
        case .setFanMode:
            guard let mode = req.fanMode else { return HelperResponse(ok: false, message: "Missing fan mode") }
            if let c = req.celsius { config.autoMaxCelsius = min(105, max(50, c)) }
            if let err = applyFanMode(mode) { return HelperResponse(ok: false, message: err, status: status()) }
            saveConfig()
        case .setFanAuto:
            guard let fan = req.fan else { return HelperResponse(ok: false, message: "Missing fan") }
            setFanAuto(fan)
            config.manualFans.removeValue(forKey: String(fan))
            if config.manualFans.isEmpty { endFanTestMode() }
            saveConfig()
        case .allFansAuto:
            for i in 0..<Fans.count() { setFanAuto(i) }
            config.manualFans = [:]
            config.fanMode = .system
            boosting = false
            endFanTestMode()
            saveConfig()
        }
        return HelperResponse(ok: true, status: status())
    }

    // MARK: Periodic work

    func tick() {
        tickBattery()
        tickAutoMax()
        // macOS's thermal daemon can take fans back; re-apply manual speeds.
        for (key, rpm) in config.manualFans {
            guard let i = Int(key) else { continue }
            let mode = SMC.readDouble("F\(i)Md") ?? 0
            let target = SMC.readDouble("F\(i)Tg") ?? 0
            if mode != 1 || abs(target - rpm) > 50 { _ = setFanManual(i, rpm: rpm) }
        }
    }

    func applyOnStart() {
        loadConfig()
        if config.fanMode == .autoMax { config.manualFans = [:] } // start from system control
        for (key, rpm) in config.manualFans {
            if let i = Int(key) { _ = setFanManual(i, rpm: rpm) }
        }
        tickBattery()
    }

    /// Put everything back the way macOS expects it.
    func restoreDefaults() {
        setCharging(allowed: true)
        setAdapter(enabled: true)
        for i in 0..<Fans.count() { setFanAuto(i) }
        endFanTestMode()
    }

    // MARK: Battery

    func readBattery() -> BatteryReading { BatteryReader.read() }

    var chargeKeys: String {
        if SMC.exists("CHTE") { return "CHTE" }
        if SMC.exists("CH0B") { return "CH0B/CH0C" }
        return "none"
    }

    var chargingInhibited: Bool {
        if let v = SMC.read("CHTE") { return v.bytes.first.map { $0 != 0 } ?? false }
        if let v = SMC.read("CH0B") { return v.bytes.first.map { $0 != 0 } ?? false }
        return false
    }

    var adapterDisabled: Bool {
        if let v = SMC.read("CHIE") { return v.bytes.first.map { $0 != 0 } ?? false }
        if let v = SMC.read("CH0I") { return v.bytes.first.map { $0 != 0 } ?? false }
        return false
    }

    func setCharging(allowed: Bool) {
        var ok = true
        if SMC.exists("CHTE") {
            ok = SMC.write("CHTE", bytes: allowed ? [0, 0, 0, 0] : [1, 0, 0, 0])
        } else if SMC.exists("CH0B") {
            let v: UInt8 = allowed ? 0x00 : 0x02
            ok = SMC.write("CH0B", bytes: [v]) && SMC.write("CH0C", bytes: [v])
        } else {
            ok = false
        }
        if !ok { lastError = "Couldn't change charging (SMC write failed)." }
    }

    func setAdapter(enabled: Bool) {
        var ok = true
        if SMC.exists("CHIE") {
            ok = SMC.write("CHIE", bytes: [enabled ? 0x00 : 0x08])
        } else if SMC.exists("CH0I") {
            ok = SMC.write("CH0I", bytes: [enabled ? 0x00 : 0x01])
        } else if !enabled {
            ok = false
        }
        if !ok { lastError = "Couldn't switch the power adapter (SMC write failed)." }
    }

    private func checkSchedule(now: Date) {
        let s = config.battery.topUp
        guard s.enabled else { return }
        let cal = Calendar.current
        guard let today = cal.date(bySettingHour: s.hour, minute: s.minute, second: 0, of: now) else { return }
        let weekday = cal.component(.weekday, from: today)
        if (s.weekday == 0 || s.weekday == weekday) && lastTick < today && today <= now {
            topUpActive = true
        }
    }

    private var stateText = "Starting"

    func tickBattery() {
        let now = Date()
        checkSchedule(now: now)
        lastTick = now
        lastError = nil
        let cfg = config.battery
        let b = readBattery()

        guard cfg.enabled else {
            if chargingInhibited { setCharging(allowed: true) }
            if adapterDisabled { setAdapter(enabled: true) }
            discharging = false
            stateText = "Charge limit off"
            return
        }

        if topUpActive {
            if chargingInhibited { setCharging(allowed: true) }
            if adapterDisabled { setAdapter(enabled: true) }
            discharging = false
            if b.percent >= 100 || (b.pluggedIn && !b.charging && b.percent >= 99) {
                topUpActive = false
            } else {
                stateText = "Charging to 100% (top-up)"
                return
            }
        }

        guard b.pluggedIn else {
            if adapterDisabled { setAdapter(enabled: true) }
            discharging = false
            stateText = "On battery"
            return
        }

        if discharging {
            if b.percent <= cfg.minPercent {
                discharging = false
                setAdapter(enabled: true)
                setCharging(allowed: true)
                stateText = "Charging to \(cfg.maxPercent)%"
            } else {
                stateText = "Discharging to \(cfg.minPercent)%"
            }
            return
        }

        if b.percent >= cfg.maxPercent {
            setCharging(allowed: false)
            if cfg.dischargeOnAC {
                discharging = true
                setAdapter(enabled: false)
                stateText = "Discharging to \(cfg.minPercent)%"
            } else {
                stateText = "Holding at \(b.percent)%"
            }
        } else if chargingInhibited && b.percent > cfg.minPercent {
            stateText = "Paused until \(cfg.minPercent)%"
        } else {
            setCharging(allowed: true)
            stateText = "Charging to \(cfg.maxPercent)%"
        }
    }

    func willSleep() {
        let cfg = config.battery
        guard cfg.enabled, cfg.stopWhenSleeping, !topUpActive else { return }
        // No discharging while asleep, and no charging past the limit we can't watch.
        setAdapter(enabled: true)
        discharging = false
        if readBattery().percent >= cfg.minPercent { setCharging(allowed: false) }
    }

    // MARK: Fans

    private var hasFanTestMode: Bool { SMC.exists("Ftst") }

    /// Returns an error message, or nil on success.
    func setFanManual(_ i: Int, rpm: Double) -> String? {
        guard i >= 0, i < Fans.count() else { return "No fan \(i)" }
        let lo = SMC.readDouble("F\(i)Mn") ?? 0
        let hi = SMC.readDouble("F\(i)Mx") ?? 10000
        let value = min(hi, max(lo, rpm))
        if hasFanTestMode {
            // Apple Silicon: take fans away from thermalmonitord first.
            SMC.write("Ftst", bytes: [1])
        }
        var modeSet = false
        for _ in 0..<20 {
            if SMC.writeDouble("F\(i)Md", 1) { modeSet = true; break }
            usleep(250_000)
        }
        if !modeSet && !SMC.exists("F\(i)Md") {
            // Intel: manual bitmask in "FS! "
            if let cur = SMC.read("FS! "), cur.bytes.count >= 2 {
                var mask = UInt16(cur.bytes[0]) << 8 | UInt16(cur.bytes[1])
                mask |= (1 << UInt16(i))
                modeSet = SMC.write("FS! ", bytes: [UInt8(mask >> 8), UInt8(mask & 0xff)])
            }
        }
        guard modeSet else { return "macOS refused manual fan mode." }
        guard SMC.writeDouble("F\(i)Tg", value) else { return "Couldn't set the fan target." }
        return nil
    }

    func setFanAuto(_ i: Int) {
        if SMC.exists("F\(i)Md") {
            SMC.writeDouble("F\(i)Md", 0)
        } else if let cur = SMC.read("FS! "), cur.bytes.count >= 2 {
            var mask = UInt16(cur.bytes[0]) << 8 | UInt16(cur.bytes[1])
            mask &= ~(1 << UInt16(i))
            SMC.write("FS! ", bytes: [UInt8(mask >> 8), UInt8(mask & 0xff)])
        }
    }

    /// Returns an error message, or nil.
    private func applyFanMode(_ mode: FanMode) -> String? {
        config.fanMode = mode
        boosting = false
        switch mode {
        case .system, .autoMax:
            for i in 0..<Fans.count() { setFanAuto(i) }
            config.manualFans = [:]
            endFanTestMode()
            if mode == .autoMax { tickAutoMax() }
            return nil
        case .max:
            return setAllFansToMax()
        }
    }

    private func setAllFansToMax() -> String? {
        var firstError: String?
        for i in 0..<Fans.count() {
            let hi = SMC.readDouble("F\(i)Mx") ?? 6000
            if let err = setFanManual(i, rpm: hi) { firstError = firstError ?? err } else { config.manualFans[String(i)] = hi }
        }
        return firstError
    }

    private static let autoMaxHysteresis = 10.0

    /// Auto Max: full speed when the hottest chip sensor reaches the threshold,
    /// back to macOS when it's 10 °C cooler and at least 60 s have passed.
    private func tickAutoMax() {
        guard config.fanMode == .autoMax else { return }
        let threshold = config.autoMaxCelsius ?? 85
        let chip = Temperatures.read().filter { s in
            let n = s.name.lowercased()
            return n.contains("tdie") || n.contains("cpu") || n.contains("soc") || n.contains("pmu")
        }.map(\.celsius).max()
        guard let hottest = chip else { return }
        if !boosting && hottest >= threshold {
            boosting = true
            boostStarted = Date()
            _ = setAllFansToMax()
        } else if boosting && hottest <= threshold - Self.autoMaxHysteresis && Date().timeIntervalSince(boostStarted) >= 60 {
            boosting = false
            for i in 0..<Fans.count() { setFanAuto(i) }
            config.manualFans = [:]
            endFanTestMode()
        }
    }

    private func endFanTestMode() {
        if hasFanTestMode { SMC.write("Ftst", bytes: [0]) }
    }

    // MARK: Status

    func status() -> HelperStatus {
        let b = readBattery()
        return HelperStatus(
            version: HelperInfo.version,
            config: config,
            batteryPercent: b.percent,
            pluggedIn: b.pluggedIn,
            charging: b.charging,
            chargingInhibited: chargingInhibited,
            adapterDisabled: adapterDisabled,
            topUpActive: topUpActive,
            state: stateText,
            chargeKeys: chargeKeys,
            lastError: lastError
        )
        .with { $0.fanBoosting = boosting }
    }
}

private extension HelperStatus {
    func with(_ change: (inout HelperStatus) -> Void) -> HelperStatus {
        var copy = self
        change(&copy)
        return copy
    }
}
