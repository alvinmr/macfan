import Testing
@testable import MacFanCore

@Suite("CPU temperature")
struct CPUTemperatureTests {
    private func hid(_ product: String, _ celsius: Double, suffix: String = "") -> SensorReading {
        let sensor = Sensor(id: "hid.\(product)\(suffix)", name: product, category: .cpu,
                            source: .hid, rawKey: product, isIdentified: true)
        return SensorReading(sensor: sensor, celsius: celsius)
    }

    @Test func `uses one HID group per sample and includes repeated products`() {
        let soc = [hid("SOC MTR Temp Sensor0", 32.5)]
        let die = [hid("PMU tdie1", 36.25), hid("PMU tdie1", 38.25, suffix: "#1"), hid("PMU tdie2", 37.25)]
        let acc = [hid("eACC Temp Sensor0", 40), hid("pACC Temp Sensor1", 55)]
        #expect(SensorCatalog.cpuAverage(from: soc + die + acc) == 47.5)
        #expect(SensorCatalog.cpuAverage(from: soc + die + [hid("pACC", .nan)]) == 37.25)
        #expect(SensorCatalog.cpuAverage(from: soc + [hid("PMU tdie1", 0)]) == 32.5)
        #expect(SensorCatalog.cpuAverage(from: [hid("PMU tdev1", 45), Fixtures.reading(65)]) == nil)
        #expect(SensorCatalog.cpuAverage(from: []) == nil)
    }

    @Test func `CPU average is for display and never lowers a curve or a warning`() throws {
        var snapshot = Fixtures.snapshot([
            Fixtures.reading(91, id: "cpu"), Fixtures.reading(43, category: .gpu, id: "gpu"),
        ])
        snapshot.cpuAverage = 37.5
        let summaries = snapshot.summaries()
        let cpu = try #require(summaries.first { $0.category == .cpu })
        #expect(cpu.displayCelsius == 37.5)
        #expect(HistoryStore.key(for: cpu) == HistoryStore.cpuAverageKey)
        #expect(cpu.hottest.celsius == 91)
        #expect(cpu.level == .hot)
        #expect(summaries.first { $0.category == .gpu }?.displayCelsius == 43)
        #expect(snapshot.menuBarTemperature(sensorID: nil)?.celsius == 37.5)
        #expect(snapshot.menuBarTemperature(sensorID: nil)?.level == .hot)
        #expect(snapshot.menuBarTemperature(sensorID: "gpu")?.celsius == 43)
        #expect(snapshot.menuBarTemperature(sensorID: "smc.Tf26")?.celsius == 37.5)
        #expect(TemperatureSource.hottestCPU.temperature(in: snapshot) == 91)
        #expect(TemperatureSource.sensor(id: "smc.Tf26").temperature(in: snapshot) == nil)
        #expect(snapshot.worstLevel == .hot)
    }

    @Test func `average and hottest histories remain separate when the HID group disappears`() {
        var history = HistoryStore()
        var snapshot = Fixtures.snapshot([Fixtures.reading(48), Fixtures.reading(51)])
        snapshot.cpuAverage = 37.5
        history.record(snapshot)
        snapshot.cpuAverage = nil
        history.record(snapshot)
        #expect(snapshot.summaries().first?.displayCelsius == 51)
        #expect(snapshot.summaries().first.map { HistoryStore.key(for: $0) } == HistoryStore.key(for: .cpu))
        #expect(snapshot.menuBarTemperature(sensorID: nil)?.celsius == 51)
        #expect(history.values(for: HistoryStore.cpuAverageKey) == [37.5])
        #expect(history.values(for: HistoryStore.key(for: .cpu)) == [51, 51])
    }

    @Test func `the display average cannot substitute for missing safety data`() {
        var planner = CoolingPlanner()
        var settings = CoolingSettings()
        settings.mode = .curve
        var snapshot = Fixtures.snapshot([Fixtures.reading(101)])
        snapshot.cpuAverage = 37
        #expect(planner.decide(settings: settings, snapshot: snapshot) == .system(.emergency))
        snapshot.readings = []
        #expect(planner.decide(settings: settings, snapshot: snapshot) == .system(.emergency))
        #expect(snapshot.menuBarTemperature(sensorID: nil) == nil)
        var fresh = CoolingPlanner()
        #expect(fresh.decide(settings: settings, snapshot: snapshot) == .system(.noData))
    }
}
