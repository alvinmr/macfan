import Darwin
import Foundation
import SMCKit

/// A plain-text description of this Mac as MacFan sees it, for bug reports: the model,
/// every sensor and fan, and the raw SMC keys behind them.
///
/// It holds nothing personal: no serial number, user name, file paths or list of apps.
/// People attach it to public GitHub issues, so keep it that way.
public enum DiagnosticsReport {
    /// One labelled line, for details only the caller knows (helper status, settings…).
    public typealias Detail = (label: String, value: String)

    /// - Parameters:
    ///   - details: shown under "MacFan", after the version.
    ///   - log: recent log lines, newest last, shown at the end.
    public static func make(
        monitor: HardwareMonitor,
        appVersion: String?,
        details: [Detail] = [],
        log: [String] = [],
        now: Date = Date()
    ) async -> String {
        let snapshot = await monitor.snapshot(at: now)
        var report = Report()

        report.section("MacFan diagnostics")
        report.line("Created", now.formatted(.iso8601))
        report.line("MacFan", appVersion ?? "unknown")
        for detail in details { report.line(detail.label, detail.value) }

        report.section("Mac")
        report.line("Model", sysctlString("hw.model") ?? "unknown")
        report.line("Chip", sysctlString("machdep.cpu.brand_string") ?? "unknown")
        report.line("Architecture", architecture)
        report.line("Cores", coreDescription)
        report.line("Memory", ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory))
        report.line("macOS", ProcessInfo.processInfo.operatingSystemVersionString)
        report.line("Thermal state", thermalState)
        report.line("SMC", await monitor.hasSMC ? "available" : "not available")

        report.section("Fans (\(snapshot.fans.count))")
        if snapshot.fans.isEmpty { report.text("none reported") }
        for fan in snapshot.fans {
            let target = fan.targetRPM.map { ", target \(Int($0))" } ?? ""
            let limits = fan.hasKnownLimits ? "" : ", limits unknown"
            report.text("\(fan.index) \(fan.name): \(Int(fan.currentRPM)) rpm (min \(Int(fan.minimumRPM)), max \(Int(fan.maximumRPM))\(target), \(fan.isManual ? "manual" : "auto")\(limits))")
        }

        let readings = snapshot.readings.sorted(by: SensorReading.displayOrder)
        report.section("Sensors (\(readings.count), \(readings.filter { !$0.sensor.isIdentified }.count) unidentified)")
        for reading in readings {
            let name = reading.sensor.isIdentified ? reading.sensor.name : "(unidentified)"
            report.text([
                reading.sensor.category.rawValue.padded(to: 10),
                name.padded(to: 28),
                reading.sensor.id.padded(to: 26),
                String(format: "%6.1f °C", reading.celsius),
            ].joined(separator: " "))
        }

        report.section("Power")
        report.line("System", snapshot.systemPower.map { String(format: "%.1f W", $0) } ?? "not reported")
        if let battery = snapshot.battery {
            report.line("Battery health", "\(Int((battery.health * 100).rounded()))% (\(battery.condition.rawValue))")
            report.line("Cycles", "\(battery.cycleCount) of \(battery.ratedCycles)")
            report.line("Charge", "\(Int((battery.charge * 100).rounded()))%\(battery.isCharging ? ", charging" : "")\(battery.isPluggedIn ? ", plugged in" : "")")
            if let watts = battery.power { report.line("Battery power", String(format: "%+.1f W", watts)) }
            if let adapter = battery.adapterWatts { report.line("Adapter", "\(adapter) W") }
        } else {
            report.line("Battery", "none")
        }

        report.section("SMC fan and temperature keys")
        report.text(smcKeys())

        if !log.isEmpty {
            report.section("Recent log")
            log.forEach { report.text($0) }
        }

        report.section("Privacy")
        report.text("This report has no serial number, user name, file paths or list of apps.")
        return report.text
    }

    /// Fan keys (F…) and temperature keys (T…) with their type and value. Fan keys show raw
    /// bytes too: their encoding differs between Macs, which is what most fan bugs come down to.
    static func smcKeys() -> String {
        guard let smc = try? SMCConnection(), let keys = try? smc.allKeys() else { return "SMC not readable" }
        var lines: [String] = []
        for key in keys {
            let name = key.name
            guard name.hasPrefix("F") || name.hasPrefix("T"), let info = try? smc.info(for: key) else { continue }
            if name.hasPrefix("T"), !SensorCatalog.isTemperatureType(info.dataType) { continue }
            let value = smc.double(key).map { String(format: "%9.2f", $0) } ?? "        ?"
            var line = "\(name)  \(info.dataType.padded(to: 4))  \(value)"
            if name.hasPrefix("F"), let raw = try? smc.read(key) {
                line += "  " + raw.bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
            }
            lines.append(line)
        }
        return lines.isEmpty ? "no fan or temperature keys" : lines.joined(separator: "\n")
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    private static var architecture: String {
        #if arch(arm64)
        "arm64"
        #else
        sysctlInt("sysctl.proc_translated") == 1 ? "x86_64 (Rosetta)" : "x86_64"
        #endif
    }

    /// "10 (4 performance, 6 efficiency)" on Apple Silicon, "8" elsewhere.
    private static var coreDescription: String {
        let total = ProcessInfo.processInfo.processorCount
        guard let levels = sysctlInt("hw.nperflevels"), levels > 1,
              let performance = sysctlInt("hw.perflevel0.logicalcpu"),
              let efficiency = sysctlInt("hw.perflevel1.logicalcpu")
        else { return "\(total)" }
        return "\(total) (\(performance) performance, \(efficiency) efficiency)"
    }

    private static var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    private struct Report {
        private(set) var text = ""

        mutating func section(_ title: String) {
            if !text.isEmpty { text += "\n" }
            text += "## \(title)\n"
        }

        mutating func line(_ label: String, _ value: String) {
            text += "\((label + ":").padded(to: 16)) \(value)\n"
        }

        mutating func text(_ line: String) {
            text += line + "\n"
        }
    }
}

private extension String {
    func padded(to length: Int) -> String {
        count >= length ? self : padding(toLength: length, withPad: " ", startingAt: 0)
    }
}
