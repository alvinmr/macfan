import Foundation

/// Both the menu and Overview use one series of cumulative CPU counters.
public struct ActivitySampling: Sendable {
    public enum Action: Sendable {
        case wait, baseline, measure
    }

    /// Long enough for a meaningful first delta, shorter than the fastest normal tick.
    public static let firstInterval: TimeInterval = 0.6
    private var lastSample: Date?
    private var hasMeasurement = false
    private var wasVisible = false

    public init() {}

    /// The last viewer left or the Mac slept. A quick reopen can still use the cache.
    public mutating func pause() {
        wasVisible = false
    }

    /// Reserve a scan before awaiting the reader so simultaneous requests share it.
    public mutating func request(at now: Date, visible: Bool, recording: Bool) -> Action {
        defer { wasVisible = visible }
        guard visible || recording else { return .wait }
        let elapsed = lastSample.map { now.timeIntervalSince($0) } ?? .infinity
        // Slow ticks while the view stays open still yield valid deltas.
        // Only discard a long interval when resuming or sampling in the background.
        let stale = visible ? (!wasVisible && elapsed > 10) : elapsed > 30
        if elapsed < 0 || stale {
            lastSample = now
            hasMeasurement = false
            return .baseline
        }
        let minimum = visible ? (hasMeasurement ? 1.0 : Self.firstInterval) : 10.0
        guard elapsed >= minimum else { return .wait }
        lastSample = now
        hasMeasurement = true
        return .measure
    }

    /// Only reuse a result on a quick reopen. Never show data from before a reset.
    public func canReuse(at now: Date, refreshInterval: TimeInterval) -> Bool {
        guard hasMeasurement, let lastSample else { return false }
        return (0...refreshInterval).contains(now.timeIntervalSince(lastSample))
    }
}
