import Foundation
import CSupport

/// Thin Swift wrapper around the C SMC client.
public enum SMC {
    public struct Value {
        public let type: String
        public let bytes: [UInt8]
    }

    public static func read(_ key: String) -> Value? {
        var bytes = [UInt8](repeating: 0, count: 32)
        var size: UInt32 = 0
        var type = [CChar](repeating: 0, count: 5)
        let rc = bytes.withUnsafeMutableBufferPointer { b in
            type.withUnsafeMutableBufferPointer { t in
                smc_read_key(key, b.baseAddress, &size, t.baseAddress)
            }
        }
        guard rc == 0 else { return nil }
        let typeString = String(cString: type)
        return Value(type: typeString, bytes: Array(bytes.prefix(Int(size))))
    }

    @discardableResult
    public static func write(_ key: String, bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBufferPointer { b in
            smc_write_key(key, b.baseAddress, UInt32(b.count)) == 0
        }
    }

    public static func exists(_ key: String) -> Bool {
        smc_key_exists(key) == 1
    }

    /// Decodes the common numeric SMC types.
    public static func readDouble(_ key: String) -> Double? {
        guard let v = read(key) else { return nil }
        return decode(v)
    }

    public static func decode(_ v: Value) -> Double? {
        let b = v.bytes
        switch v.type {
        case "flt ":
            guard b.count >= 4 else { return nil }
            let bits = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
            return Double(Float(bitPattern: bits))
        case "fpe2":
            guard b.count >= 2 else { return nil }
            return Double((UInt16(b[0]) << 8 | UInt16(b[1])) >> 2)
        case "sp78":
            guard b.count >= 2 else { return nil }
            return Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))) / 256.0
        case "ui8 ":
            guard b.count >= 1 else { return nil }
            return Double(b[0])
        case "ui16":
            guard b.count >= 2 else { return nil }
            return Double(UInt16(b[0]) << 8 | UInt16(b[1]))
        case "ui32":
            guard b.count >= 4 else { return nil }
            return Double(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
        default:
            return nil
        }
    }

    /// Writes a number using the key's existing type (needs root).
    @discardableResult
    public static func writeDouble(_ key: String, _ value: Double) -> Bool {
        guard let current = read(key) else { return false }
        let bytes: [UInt8]
        switch current.type {
        case "flt ":
            let bits = Float(value).bitPattern
            bytes = [UInt8(bits & 0xff), UInt8((bits >> 8) & 0xff), UInt8((bits >> 16) & 0xff), UInt8((bits >> 24) & 0xff)]
        case "fpe2":
            let raw = UInt16(max(0, min(16383, value))) << 2
            bytes = [UInt8(raw >> 8), UInt8(raw & 0xff)]
        case "ui8 ":
            bytes = [UInt8(max(0, min(255, value)))]
        default:
            return false
        }
        return write(key, bytes: bytes)
    }
}

/// Fan readings (no root needed).
public struct FanInfo: Identifiable, Equatable {
    public let id: Int
    public let current: Double
    public let minimum: Double
    public let maximum: Double
    public let target: Double
    public let manual: Bool
}

public enum Fans {
    public static func count() -> Int {
        Int(SMC.readDouble("FNum") ?? 0)
    }

    public static func read() -> [FanInfo] {
        (0..<count()).map { i in
            FanInfo(
                id: i,
                current: SMC.readDouble("F\(i)Ac") ?? 0,
                minimum: SMC.readDouble("F\(i)Mn") ?? 0,
                maximum: SMC.readDouble("F\(i)Mx") ?? 0,
                target: SMC.readDouble("F\(i)Tg") ?? 0,
                manual: (SMC.readDouble("F\(i)Md") ?? 0) == 1
            )
        }
    }
}

/// Temperature readings (no root needed).
public struct TempSensor: Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let celsius: Double
}

public enum Temperatures {
    public static func read() -> [TempSensor] {
        let max = 128
        var names = [CChar](repeating: 0, count: max * 64)
        var values = [Double](repeating: 0, count: max)
        let n = names.withUnsafeMutableBufferPointer { nb in
            values.withUnsafeMutableBufferPointer { vb in
                hid_read_temperatures(nb.baseAddress, vb.baseAddress, Int32(max))
            }
        }
        var result: [String: (sum: Double, count: Int)] = [:]
        for i in 0..<Int(n) {
            let slice = Array(names[(i * 64)..<(i * 64 + 64)])
            let name = String(cString: slice)
            // Several sensors share a name; average them.
            let e = result[name] ?? (0, 0)
            result[name] = (e.sum + values[i], e.count + 1)
        }
        // Intel Macs / fallback: a few well-known SMC keys.
        if result.isEmpty {
            for (key, label) in [("TC0P", "CPU proximity"), ("TC0D", "CPU die"), ("TG0P", "GPU proximity"), ("TB0T", "Battery")] {
                if let t = SMC.readDouble(key), t > 0 { result[label] = (t, 1) }
            }
        }
        return result
            .map { TempSensor(name: $0.key, celsius: $0.value.sum / Double($0.value.count)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
