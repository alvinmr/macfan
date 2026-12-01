import Foundation
import Testing
@testable import MacFanCore

/// Settings exactly as earlier MacFans stored them. Every later MacFan must read them back
/// unchanged: a user's hand-drawn curve shouldn't vanish in an update. If one of these
/// stops decoding, teach the decoder the old shape rather than changing the fixture.
@Suite("Stored settings format")
struct SettingsFormatTests {
    static let coolingSettings0_4 = """
        {"mode":"curve","preset":"custom","fixedSpeed":0.35,"source":{"sensor":{"id":"smc.Tp09"}},
        "customCurve":{"points":[{"temperature":40,"speed":0},{"temperature":70,"speed":0.5},{"temperature":90,"speed":1}]}}
        """

    static let powerProfiles0_4 = #"{"isEnabled":true,"onBattery":"automatic","onAdapter":"max"}"#

    @Test func `cooling settings from 0.4 still load`() throws {
        let settings = try JSONDecoder().decode(CoolingSettings.self, from: Data(Self.coolingSettings0_4.utf8))
        #expect(settings.mode == .curve)
        #expect(settings.preset == .custom)
        #expect(settings.fixedSpeed == 0.35)
        #expect(settings.source == .sensor(id: "smc.Tp09"))
        #expect(settings.customCurve.points.map(\.temperature) == [40, 70, 90])
        #expect(settings.activeCurve == settings.customCurve)
    }

    @Test func `every temperature source keeps its stored shape`() throws {
        let sources: [TemperatureSource] = [.hottestCPU, .hottestGPU, .hottestOverall, .sensor(id: "hid.PMU tdie1")]
        let stored = [#"{"hottestCPU":{}}"#, #"{"hottestGPU":{}}"#, #"{"hottestOverall":{}}"#, #"{"sensor":{"id":"hid.PMU tdie1"}}"#]
        for (source, json) in zip(sources, stored) {
            #expect(try JSONDecoder().decode(TemperatureSource.self, from: Data(json.utf8)) == source)
        }
    }

    @Test func `power profiles from 0.4 still load`() throws {
        let profiles = try JSONDecoder().decode(PowerProfiles.self, from: Data(Self.powerProfiles0_4.utf8))
        #expect(profiles.isEnabled)
        #expect(profiles.mode(onBattery: true) == .automatic)
        #expect(profiles.mode(onBattery: false) == .max)
    }

    @Test func `stored raw values never change`() {
        #expect(CoolingMode.allCases.map(\.rawValue) == ["automatic", "curve", "fixed", "max"])
        #expect(CurvePreset.allCases.map(\.rawValue) == ["quiet", "balanced", "performance", "custom"])
        #expect(TemperatureUnit.allCases.map(\.rawValue).sorted() == ["celsius", "fahrenheit"])
    }
}
