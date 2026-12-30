import Testing
@testable import MacFanCore

@MainActor
@Suite("Fan speed feedback")
struct FanRPMTests {
    private final class Clock {
        var time = ContinuousClock.now
    }

    private func fan(_ actual: Double, target: Double? = 6000) -> FanStatus {
        FanStatus(index: 1, name: "Right fan", currentRPM: actual, minimumRPM: 1200,
                  maximumRPM: 6000, targetRPM: target, isManual: true)
    }

    @Test func `switching power profiles cannot acknowledge a stalled fan`() async {
        let clock = Clock()
        let commander = FakeCommander()
        let engine = FanControlEngine(commander: commander, now: { clock.time })
        var profiles = PowerProfiles()
        profiles.isEnabled = true
        var settings = CoolingSettings()
        settings.mode = profiles.mode(onBattery: false)
        let snapshot = Fixtures.snapshot([Fixtures.reading(70)], fans: [Fixtures.fan(current: 0)])
        for _ in 0...12 {
            await engine.update(settings: settings, snapshot: snapshot)
            clock.time += .seconds(1)
        }
        guard case .failed = engine.state else {
            Issue.record("Expected the stall to stop manual control")
            return
        }
        let before = commander.log
        settings.mode = profiles.mode(onBattery: true)
        await engine.update(settings: settings, snapshot: snapshot)
        #expect(engine.state == .system)
        settings.mode = profiles.mode(onBattery: false)
        await engine.update(settings: settings, snapshot: snapshot)
        #expect(commander.log == before)
        guard case .failed = engine.state else {
            Issue.record("Expected the fault to survive the power change")
            return
        }

        engine.userSelectedAutomatic()
        settings.mode = .automatic
        await engine.update(settings: settings, snapshot: snapshot)
        settings.mode = profiles.mode(onBattery: false)
        await engine.update(settings: settings, snapshot: snapshot)
        #expect(commander.log == before + ["target 0"])
    }

    @Test(arguments: [0.0, 1200.0, 4700.0])
    func `sustained underspeed hands back both fans until Automatic`(actual: Double) async {
        let clock = Clock()
        let commander = FakeCommander()
        let engine = FanControlEngine(commander: commander, now: { clock.time })
        var settings = CoolingSettings()
        settings.mode = .max
        let snapshot = Fixtures.snapshot([], fans: [Fixtures.fan(current: 6000), fan(actual)])
        await engine.update(settings: settings, snapshot: snapshot)
        for _ in 0..<11 {
            clock.time += .seconds(1)
            await engine.update(settings: settings, snapshot: snapshot)
        }
        #expect(commander.log.last == "restore")
        guard case .failed(let message) = engine.state else {
            Issue.record("Expected a latched fan error")
            return
        }
        #expect(message.contains("Right fan"))
        let before = commander.log
        await engine.update(settings: settings, snapshot: snapshot)
        #expect(commander.log == before)
        engine.userSelectedAutomatic()
        settings.mode = .automatic
        await engine.update(settings: settings, snapshot: snapshot)
        settings.mode = .max
        await engine.update(settings: settings, snapshot: snapshot)
        #expect(commander.log.suffix(2) == ["target 0", "target 1"])
    }

    @Test func `an ignored target is detected even when the fan is still fast`() async {
        let clock = Clock()
        let commander = FakeCommander()
        let engine = FanControlEngine(commander: commander, now: { clock.time })
        var settings = CoolingSettings()
        settings.mode = .max
        let snapshot = Fixtures.snapshot([], fans: [Fixtures.fan(current: 6000), fan(6000, target: 2400)])
        await engine.update(settings: settings, snapshot: snapshot)
        await engine.update(settings: settings, snapshot: snapshot)
        clock.time += .seconds(5)
        commander.failRestore = true
        await engine.update(settings: settings, snapshot: snapshot)
        #expect(engine.state == .failed("Couldn't give the fans back to macOS"))
        commander.failRestore = false
        await engine.update(settings: settings, snapshot: snapshot)
        #expect(commander.log.suffix(2) == ["restore", "restore"])
    }

    @Test func `spin up, target rounding and faster fans are allowed`() {
        var verifier = FanRPMVerifier()
        let start = ContinuousClock.now
        verifier.sent(6000, to: 1)
        #expect(verifier.failure(for: [fan(0, target: 1200)], at: start) == nil)
        #expect(verifier.failure(for: [fan(3000, target: 5999)], at: start + .seconds(4)) == nil)
        #expect(verifier.failure(for: [fan(5200)], at: start + .seconds(9)) == nil)
        verifier.sent(3000, to: 1)
        #expect(verifier.failure(for: [fan(5200, target: nil)], at: start + .seconds(15)) == nil)
        #expect(verifier.failure(for: [fan(3400, target: 3000)], at: start + .seconds(30)) == nil)
    }

    @Test func `changing targets cannot mask a stall without target readback`() {
        var verifier = FanRPMVerifier()
        let start = ContinuousClock.now
        for second in 0...10 {
            verifier.sent(3000 + Double(second) * 100, to: 1)
            let failure = verifier.failure(for: [fan(0, target: nil)], at: start + .seconds(second))
            #expect((failure != nil) == (second == 10))
        }
    }
}
