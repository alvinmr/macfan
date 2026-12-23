/// Check the preceding command against later polls, allowing time for the fan to spin up.
/// Repeated writes are heartbeats. They must not restart the grace period.
struct FanRPMVerifier {
    private struct Feedback {
        var requested: Double
        var targetMismatch: ContinuousClock.Instant?
        var underspeed: ContinuousClock.Instant?
    }

    private var feedback: [Int: Feedback] = [:]

    mutating func sent(_ rpm: Double, to index: Int) {
        feedback[index, default: Feedback(requested: rpm)].requested = rpm
    }

    mutating func failure(for fans: [FanStatus], at now: ContinuousClock.Instant) -> String? {
        for fan in fans {
            guard var previous = feedback[fan.index] else { continue }
            let requested = previous.requested
            // Some controllers don't expose the target. Actual RPM still matters there.
            let mismatch = fan.targetRPM.map {
                !$0.isFinite || abs($0 - requested) > max(100, requested * 0.05)
            } ?? false
            previous.targetMismatch = mismatch ? previous.targetMismatch ?? now : nil
            let slow = !fan.currentRPM.isFinite || fan.currentRPM < requested * 0.8
            previous.underspeed = slow ? previous.underspeed ?? now : nil
            feedback[fan.index] = previous

            if let since = previous.targetMismatch, now - since >= .seconds(5) {
                return "\(fan.name) didn't confirm the requested RPM"
            }
            if let since = previous.underspeed, now - since >= .seconds(10) {
                return "\(fan.name) stayed below 80% of the requested RPM"
            }
        }
        return nil
    }
}
