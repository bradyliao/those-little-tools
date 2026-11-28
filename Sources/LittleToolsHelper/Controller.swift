import Foundation
import IOKit.ps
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
            endFanTestMode()
            saveConfig()
        }
        return HelperResponse(ok: true, status: status())
    }

    // MARK: Periodic work

    func tick() {
        tickBattery()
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

    struct Battery {
        var percent: Int
        var pluggedIn: Bool
        var charging: Bool
    }

    func readBattery() -> Battery {
        var b = Battery(percent: 0, pluggedIn: false, charging: false)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return b }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            if let type = d[kIOPSTypeKey] as? String, type != kIOPSInternalBatteryType { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            b.percent = max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur
            b.charging = d[kIOPSIsChargingKey] as? Bool ?? false
        }
        // The adapter stays "connected" even when we switch it off to discharge.
        b.pluggedIn = IOPSCopyExternalPowerAdapterDetails() != nil
        return b
    }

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
    }
}
