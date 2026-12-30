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

    public init() {}

    /// Reserve a scan before awaiting the reader so simultaneous requests share it.
    public mutating func request(at now: Date, visible: Bool, recording: Bool) -> Action {
        guard visible || recording else { return .wait }
        let elapsed = lastSample.map { now.timeIntervalSince($0) } ?? .infinity
        if elapsed < 0 || elapsed > (visible ? 10 : 30) {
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
