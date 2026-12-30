import Foundation
import Observation

/// Sends fan commands to whatever can execute them: the privileged helper in the app,
/// a fake in tests.
@MainActor
public protocol FanCommanding {
    var isReady: Bool { get }
    func setTarget(rpm: Double, fanIndex: Int) async throws
    func restoreSystemControl() async throws
    /// A bounded, synchronous hand-back for sleep and termination. True only on confirmation.
    func restoreSystemControlBlocking() -> Bool
}

/// Applies `CoolingPlanner` decisions to the hardware.
///
/// Fans are handed back to macOS when the user picks Automatic, during an emergency or
/// missing data, before sleep, after a failed write, and on quit. The helper independently
/// does the same if the app vanishes or goes silent.
///
/// The rules that keep that promise:
/// - Mark control before writing. An unconfirmed hand-back must be retried before new targets.
/// - `suspend()` invalidates any update in flight; an update checks after every `await`,
///   so no target can follow the hand-back.
@MainActor
@Observable
public final class FanControlEngine {
    public enum State: Equatable, Sendable {
        /// macOS is in charge.
        case system
        /// A part got critically hot; macOS is in charge until it cools down.
        case emergency
        /// There's no temperature data to act on; macOS is in charge.
        case noData
        /// MacFan is driving the fans at this 0…1 speed.
        case controlling(speed: Double)
        /// The chosen mode needs the helper, which isn't ready.
        case needsHelper
        case failed(String)
    }

    public private(set) var state: State = .system
    /// The temperature the curve is reacting to right now.
    public private(set) var curveTemperature: Double?

    @ObservationIgnored private var planner = CoolingPlanner()
    private enum Ownership {
        case startup  // Clear leftover manual control if a helper is available.
        case system
        case manual
        case restorePending
    }
    @ObservationIgnored private var ownership = Ownership.startup
    @ObservationIgnored private var isSuspended = false
    /// Bumped by `suspend()`. An update started under an older generation stops at its next `await`.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastWake: ContinuousClock.Instant?
    @ObservationIgnored private let commander: any FanCommanding

    public init(commander: any FanCommanding) {
        self.commander = commander
    }

    public func update(settings: CoolingSettings, snapshot: HardwareSnapshot) async {
        guard !isSuspended else { return }
        let started = generation

        // Record fresh thermal readings even if a pending restore fails. A stale
        // sample may trigger a hand-back but cannot update the planner.
        let decision: CoolingDecision?
        if let lastWake, snapshot.sampleStarted < lastWake {
            decision = settings.mode == .automatic ? .system(.userChoice) : nil
        } else {
            decision = planner.decide(settings: settings, snapshot: snapshot)
        }
        if ownership == .restorePending {
            guard await returnToSystem(), generation == started else { return }
            state = .system
        }
        guard let decision else { return }
        switch decision {
        case .system(let reason):
            curveTemperature = nil
            guard await returnToSystem(), generation == started else { return }
            state = switch reason {
            case .userChoice: .system
            case .emergency: .emergency
            case .noData: .noData
            }

        case .manual(let speed, let temperature):
            curveTemperature = temperature
            guard commander.isReady else {
                state = .needsHelper
                return
            }
            guard snapshot.fans.allSatisfy(\.hasKnownLimits) else {
                state = .failed("This Mac didn't report its fans' speed limits")
                await returnToSystem()
                return
            }
            guard !snapshot.fans.isEmpty else { return }
            ownership = .manual
            do {
                // Sent every tick even when unchanged: it doubles as the helper's heartbeat.
                for fan in snapshot.fans {
                    try await commander.setTarget(rpm: fan.rpm(forSpeed: speed), fanIndex: fan.index)
                    guard generation == started else { return }
                }
                state = .controlling(speed: speed)
            } catch {
                guard generation == started else { return }
                state = .failed(error.localizedDescription)
                // A write may have failed halfway, leaving some fans manual.
                await returnToSystem(keepingState: true)
            }
        }
    }

    /// Before sleep: give the fans back and stop until `resume()`.
    public func suspend() {
        isSuspended = true
        generation += 1
        curveTemperature = nil
        // Finish the bounded attempt inside the sleep notification, before wake can run.
        guard needsRestore else {
            state = .system
            return
        }
        ownership = .restorePending
        if commander.isReady && commander.restoreSystemControlBlocking() {
            ownership = .system
            state = .system
        } else {
            state = .failed("Couldn't give the fans back to macOS")
        }
    }

    public func resume() {
        lastWake = .now
        isSuspended = false
    }

    /// On quit. Synchronous because the process is about to exit.
    public func shutdown() {
        isSuspended = true
        generation += 1
        if needsRestore, commander.isReady {
            _ = commander.restoreSystemControlBlocking()
        }
    }

    private var needsRestore: Bool {
        switch ownership {
        case .startup: commander.isReady
        case .system: false
        case .manual, .restorePending: true
        }
    }

    @discardableResult
    private func returnToSystem(keepingState: Bool = false) async -> Bool {
        guard needsRestore else { return true }
        ownership = .restorePending
        guard commander.isReady else {
            if !keepingState { state = .failed("Couldn't give the fans back to macOS") }
            return false
        }
        let started = generation
        do {
            try await commander.restoreSystemControl()
            guard generation == started else { return false }
            ownership = .system
            return true
        } catch {
            guard generation == started else { return false }
            if !keepingState {
                state = .failed("Couldn't give the fans back to macOS")
            }
            return false
        }
    }
}
