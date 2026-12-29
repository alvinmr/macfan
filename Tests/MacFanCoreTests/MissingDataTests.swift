import Foundation
import Testing
@testable import MacFanCore

/// R4: losing temperature data must never be read as "it's fine now".
@Suite("Missing temperature data")
struct MissingDataTests {
    let critical = SensorCategory.cpu.thresholds.critical

    func settings(_ mode: CoolingMode) -> CoolingSettings {
        var settings = CoolingSettings()
        settings.mode = mode
        settings.fixedSpeed = 0
        return settings
    }

    @Test func `an emergency doesn't end when the sensors go quiet`() {
        var planner = CoolingPlanner()
        _ = planner.decide(settings: settings(.fixed), snapshot: Fixtures.snapshot([Fixtures.reading(critical + 1)]))

        let silent = Fixtures.snapshot([])
        #expect(planner.decide(settings: settings(.fixed), snapshot: silent) == .system(.emergency))
        #expect(planner.isInEmergency)
    }

    @Test func `an emergency ends once valid readings show it cooled down`() {
        var planner = CoolingPlanner()
        _ = planner.decide(settings: settings(.fixed), snapshot: Fixtures.snapshot([Fixtures.reading(critical + 1, id: "cpu")]))
        _ = planner.decide(settings: settings(.fixed), snapshot: Fixtures.snapshot([]))

        let cooled = Fixtures.snapshot([Fixtures.reading(critical - SafetyPolicy.recoveryMargin - 1, id: "cpu")])
        #expect(planner.decide(settings: settings(.fixed), snapshot: cooled) == .manual(speed: 0, temperature: nil))
    }

    @Test(arguments: [CoolingMode.fixed, .curve])
    func `a cool battery cannot clear a missing CPU emergency`(mode: CoolingMode) {
        var planner = CoolingPlanner()
        var config = settings(mode)
        config.source = .hottestOverall
        let battery = Fixtures.reading(30, category: .battery)
        let hot = Fixtures.reading(critical, id: "cpu")
        let limit = critical - SafetyPolicy.recoveryMargin

        for readings in [[hot, battery], [battery], [Fixtures.reading(limit, id: "cpu")]] {
            #expect(planner.decide(settings: config, snapshot: Fixtures.snapshot(readings)) == .system(.emergency))
        }
        let cooled = Fixtures.snapshot([Fixtures.reading(limit - 1, id: "cpu")])
        guard case .manual = planner.decide(settings: config, snapshot: cooled) else {
            Issue.record("Expected manual control after CPU recovery")
            return
        }
    }

    @Test func `each overheated CPU sensor must report recovery`() {
        var planner = CoolingPlanner()
        let hot = Fixtures.snapshot([Fixtures.reading(critical, id: "a"), Fixtures.reading(critical, id: "b")])
        let first = Fixtures.snapshot([Fixtures.reading(40, id: "a")])
        let second = Fixtures.snapshot([Fixtures.reading(40, id: "b")])
        #expect(planner.decide(settings: settings(.fixed), snapshot: hot) == .system(.emergency))
        #expect(planner.decide(settings: settings(.fixed), snapshot: first) == .system(.emergency))
        #expect(planner.decide(settings: settings(.fixed), snapshot: second) == .manual(speed: 0, temperature: nil))
    }

    @Test(arguments: [CoolingMode.fixed, .curve])
    func `manual modes hand back to macOS without safety data`(mode: CoolingMode) {
        var planner = CoolingPlanner()
        #expect(planner.decide(settings: settings(mode), snapshot: Fixtures.snapshot([])) == .system(.noData))
    }

    @Test func `unidentified or irrelevant sensors are not safety data`() {
        var planner = CoolingPlanner()
        let snapshot = Fixtures.snapshot([
            Fixtures.reading(40, category: .other, identified: false),
            Fixtures.reading(40, category: .enclosure),
        ])
        #expect(planner.decide(settings: settings(.fixed), snapshot: snapshot) == .system(.noData))
    }

    @Test func `full speed keeps cooling without data`() {
        var planner = CoolingPlanner()
        #expect(planner.decide(settings: settings(.max), snapshot: Fixtures.snapshot([])) == .manual(speed: 1, temperature: nil))
    }

    @Test func `a curve won't follow a cooler sensor when the CPU stops reporting`() {
        var planner = CoolingPlanner()
        let curve = settings(.curve)
        _ = planner.decide(settings: curve, snapshot: Fixtures.snapshot([
            Fixtures.reading(80, id: "cpu"),
            Fixtures.reading(40, category: .storage, id: "ssd"),
        ]))

        let cpuGone = Fixtures.snapshot([Fixtures.reading(40, category: .storage, id: "ssd")])
        #expect(planner.decide(settings: curve, snapshot: cpuGone) == .system(.noData))
    }

    @Test func `a curve falls back when this Mac never had that sensor`() {
        var planner = CoolingPlanner()
        var curve = settings(.curve)
        curve.source = .hottestGPU
        let noGPU = Fixtures.snapshot([Fixtures.reading(60, id: "cpu")])
        #expect(planner.decide(settings: curve, snapshot: noGPU) != .system(.noData))
    }
}

/// R7: settings read from disk get the same validation as settings made in the app.
@Suite("Decoding cooling settings")
struct CoolingSettingsDecodingTests {
    func decodeCurve(_ points: [(Double, Double)]) throws -> FanCurve {
        let json = "{\"points\":[" + points.map { "{\"temperature\":\($0.0),\"speed\":\($0.1)}" }.joined(separator: ",") + "]}"
        return try JSONDecoder().decode(FanCurve.self, from: Data(json.utf8))
    }

    @Test func `a valid curve round-trips`() throws {
        let curve = try #require(CurvePreset.balanced.curve)
        let decoded = try JSONDecoder().decode(FanCurve.self, from: JSONEncoder().encode(curve))
        #expect(decoded == curve)
    }

    @Test(arguments: [
        [(40.0, 1.0), (80.0, 0.0)],             // hotter would mean slower
        [(80.0, 0.2), (40.0, 0.6)],             // out of order
        [(40.0, 0.2), (40.5, 0.6)],             // closer than the minimum gap
        [(10.0, 0.2), (80.0, 0.6)],             // outside the temperature range
        [(40.0, -0.1), (80.0, 0.6)],            // speed below 0
        [(40.0, 0.2), (80.0, 1.5)],             // speed above 1
        [(50.0, 0.5)],                          // a single point
    ])
    func `an invalid stored curve is rejected`(points: [(Double, Double)]) {
        #expect(throws: DecodingError.self) { try decodeCurve(points) }
    }

    @Test func `non-finite numbers are rejected`() {
        let json = #"{"points":[{"temperature":40,"speed":0},{"temperature":80,"speed":1e999}]}"#
        #expect(throws: (any Error).self) { try JSONDecoder().decode(FanCurve.self, from: Data(json.utf8)) }
    }

    @Test func `an invalid fixed speed is rejected`() throws {
        var settings = CoolingSettings()
        settings.fixedSpeed = 2
        let data = try JSONEncoder().encode(settings)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(CoolingSettings.self, from: data) }
    }

    @Test func `valid settings round-trip`() throws {
        var settings = CoolingSettings()
        settings.mode = .curve
        settings.preset = .custom
        settings.source = .sensor(id: "smc.TC0P")
        settings.fixedSpeed = 0.4
        let decoded = try JSONDecoder().decode(CoolingSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }
}
