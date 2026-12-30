import Testing
@testable import MacFanCore

@MainActor
@Suite("Incomplete fan readings")
struct MissingFanTests {
    @Test func `the very first poll must account for every reported fan`() async {
        let commander = FakeCommander()
        let engine = FanControlEngine(commander: commander)
        var settings = CoolingSettings()
        settings.mode = .max
        await engine.update(settings: settings, snapshot: .empty)
        #expect(commander.log.isEmpty)
        var partial = Fixtures.snapshot([], fans: [Fixtures.fan()])
        partial.expectedFanCount = 2
        commander.failRestore = true
        await engine.update(settings: settings, snapshot: partial)
        commander.failRestore = false
        await engine.update(settings: settings, snapshot: partial)
        #expect(commander.log == ["restore", "restore"])
    }

    @Test(arguments: [CoolingMode.fixed, .curve])
    func `restored RPM readings cannot clear a missing CPU emergency`(mode: CoolingMode) async {
        let commander = FakeCommander()
        let engine = FanControlEngine(commander: commander)
        var settings = CoolingSettings()
        settings.mode = mode
        settings.source = .hottestOverall
        let both = [Fixtures.fan(index: 0), Fixtures.fan(index: 1)]
        let battery = Fixtures.reading(30, category: .battery)
        let cool = Fixtures.reading(94, id: "cpu")
        let complete = Fixtures.snapshot([cool, battery], fans: both)
        await engine.update(settings: settings, snapshot: complete)

        let hot = Fixtures.snapshot([Fixtures.reading(100, id: "cpu"), battery], fans: [both[0]])
        await engine.update(settings: settings, snapshot: hot)
        let restored = ["target 0", "target 1", "restore"]
        #expect(commander.log == restored)
        for readings in [[battery], [Fixtures.reading(94, id: "other")], [Fixtures.reading(95, id: "cpu")]] {
            await engine.update(settings: settings, snapshot: Fixtures.snapshot(readings, fans: both))
            #expect(engine.state == .emergency)
            #expect(commander.log == restored)
        }

        await engine.update(settings: settings, snapshot: Fixtures.snapshot([cool], fans: [both[1]]))
        #expect(commander.log == restored)
        await engine.update(settings: settings, snapshot: complete)
        #expect(commander.log == restored + ["target 0", "target 1"])
    }

    @Test(arguments: [0, 1, 2])
    func `losing either or both fans stops all targets`(remaining: Int) async {
        let commander = FakeCommander()
        let engine = FanControlEngine(commander: commander)
        var settings = CoolingSettings()
        settings.mode = .max
        let both = [Fixtures.fan(index: 0), Fixtures.fan(index: 1)]
        let complete = Fixtures.snapshot([], fans: both)
        await engine.update(settings: settings, snapshot: complete)
        let partial = Fixtures.snapshot([], fans: both.filter { $0.index == remaining })
        for _ in 0..<3 { await engine.update(settings: settings, snapshot: partial) }
        #expect(commander.log == ["target 0", "target 1", "restore"])
        if case .failed = engine.state {} else { Issue.record("Expected missing fan warning") }
        await engine.update(settings: settings, snapshot: complete)
        #expect(commander.log.suffix(2) == ["target 0", "target 1"])
    }
}
