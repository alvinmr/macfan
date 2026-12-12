import Foundation

/// Everything MacFan knows about the hardware at one moment.
public struct HardwareSnapshot: Sendable {
    public var date: Date
    public var readings: [SensorReading]
    public var fans: [FanStatus]
    public var battery: BatteryInfo?
    /// Whole-system power draw in watts, where the SMC reports it (Apple Silicon).
    public var systemPower: Double?
    /// Mean of the preferred HID CPU group, for display only. Kept apart from
    /// individual readings so it can't become a control or safety input.
    public var cpuAverage: Double?

    public init(date: Date, readings: [SensorReading], fans: [FanStatus], battery: BatteryInfo?,
                systemPower: Double? = nil, cpuAverage: Double? = nil) {
        self.date = date
        self.readings = readings
        self.fans = fans
        self.battery = battery
        self.systemPower = systemPower
        self.cpuAverage = cpuAverage
    }

    public static let empty = HardwareSnapshot(date: .distantPast, readings: [], fans: [], battery: nil)

    public func reading(id: String) -> SensorReading? {
        readings.first { $0.id == id }
    }

    /// Hottest identified reading, optionally restricted to some categories.
    public func hottest(in categories: Set<SensorCategory>? = nil) -> SensorReading? {
        readings
            .filter { $0.sensor.isIdentified && (categories?.contains($0.sensor.category) ?? true) }
            .max { $0.celsius < $1.celsius }
    }

    /// Honor explicit selections. The default CPU number can be an average,
    /// but the warning symbol still reflects the hottest CPU sensor.
    public func menuBarTemperature(sensorID: String?) -> (celsius: Double, level: TemperatureLevel)? {
        if let selected = sensorID.flatMap(reading(id:)) { return (selected.celsius, selected.level) }
        if let cpu = hottest(in: [.cpu]) { return (cpuAverage ?? cpu.celsius, cpu.level) }
        return hottest().map { ($0.celsius, $0.level) }
    }

    /// One summary per category, in display order.
    public func summaries(includeUnidentified: Bool = false) -> [CategorySummary] {
        let visible = readings.filter { includeUnidentified || $0.sensor.isIdentified }
        return Dictionary(grouping: visible, by: \.sensor.category)
            .compactMap { CategorySummary(category: $0.key, readings: $0.value, cpuAverage: cpuAverage) }
            .sorted { $0.category < $1.category }
    }

    /// The most concerning level across safety-relevant sensors.
    public var worstLevel: TemperatureLevel {
        readings
            .filter { $0.sensor.isIdentified && $0.sensor.category.isSafetyRelevant }
            .map(\.level)
            .max() ?? .cool
    }
}

public struct CategorySummary: Identifiable, Hashable, Sendable {
    public let category: SensorCategory
    public let hottest: SensorReading
    public let average: Double
    public let count: Int
    public let cpuAverage: Double?
    public var displayCelsius: Double { cpuAverage ?? hottest.celsius }

    public init?(category: SensorCategory, readings: [SensorReading], cpuAverage: Double? = nil) {
        guard let hottest = readings.max(by: { $0.celsius < $1.celsius }) else { return nil }
        self.category = category
        self.hottest = hottest
        self.average = readings.map(\.celsius).reduce(0, +) / Double(readings.count)
        self.count = readings.count
        self.cpuAverage = category == .cpu ? cpuAverage : nil
    }

    public var id: SensorCategory { category }
    public var level: TemperatureLevel { hottest.level }
}
