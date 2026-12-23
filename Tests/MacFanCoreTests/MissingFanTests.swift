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
