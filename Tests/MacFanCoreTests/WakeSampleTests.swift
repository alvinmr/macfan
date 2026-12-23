import Testing
@testable import MacFanCore

@MainActor
@Suite("Post-wake fan control")
struct WakeSampleTests {
    @Test(arguments: [CoolingMode.fixed, .curve, .max])
    func `a sample collected before wake cannot drive the fans`(mode: CoolingMode) async {
        let commander = FakeCommander()
        let engine = FanControlEngine(commander: commander)
        var settings = CoolingSettings()
        settings.mode = mode
        let old = Fixtures.snapshot([Fixtures.reading(40)])

        engine.resume()
        await engine.update(settings: settings, snapshot: old)
        #expect(!commander.log.contains("target 0"))

        let fresh = Fixtures.snapshot([Fixtures.reading(60)])
        await engine.update(settings: settings, snapshot: fresh)
        #expect(commander.log.last == "target 0")

        engine.resume()
        let before = commander.log
        await engine.update(settings: settings, snapshot: fresh)
        #expect(commander.log == before)

        settings.mode = .automatic
        await engine.update(settings: settings, snapshot: fresh)
        #expect(commander.log.last == "restore")
    }
}
