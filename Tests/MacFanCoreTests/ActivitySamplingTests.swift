import Foundation
import Testing
@testable import MacFanCore

@Suite("CPU activity sampling")
struct ActivitySamplingTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func `a cold open needs one baseline and one shared first delta`() {
        var sampling = ActivitySampling()
        #expect(sampling.request(at: start, visible: true, recording: false) == .baseline)
        #expect(!sampling.canReuse(at: start, refreshInterval: 2))
        #expect(sampling.request(at: start + 0.2, visible: true, recording: true) == .wait)
        #expect(sampling.request(at: start + 0.61, visible: true, recording: false) == .measure)
        #expect(sampling.request(at: start + 0.62, visible: true, recording: false) == .wait)
        #expect(sampling.request(at: start + 2, visible: true, recording: false) == .measure)
    }

    @Test func `a recent result survives a brief close without any hidden scans`() {
        var sampling = ActivitySampling()
        _ = sampling.request(at: start, visible: true, recording: false)
        _ = sampling.request(at: start + 1, visible: true, recording: false)
        #expect(sampling.canReuse(at: start + 2.5, refreshInterval: 2))
        #expect(!sampling.canReuse(at: start + 2.5, refreshInterval: 1))
        #expect(sampling.request(at: start + 5, visible: false, recording: false) == .wait)
        #expect(sampling.request(at: start + 6, visible: true, recording: false) == .measure)
        #expect(sampling.request(at: start + 60, visible: false, recording: false) == .wait)
        #expect(sampling.request(at: start + 61, visible: true, recording: false) == .baseline)
        #expect(!sampling.canReuse(at: start + 61, refreshInterval: 5))
    }

    @Test func `slow visible ticks continue measuring until a real pause`() {
        var sampling = ActivitySampling()
        #expect(sampling.request(at: start, visible: true, recording: false) == .baseline)
        for offset in [0.65, 12, 24, 36, 48, 90] {
            #expect(sampling.request(at: start + offset, visible: true, recording: false) == .measure)
        }
        // No tick runs while the panel is closed and no hot moment is active.
        sampling.pause()
        #expect(sampling.request(at: start + 102, visible: true, recording: false) == .baseline)
        #expect(sampling.request(at: start + 114, visible: true, recording: false) == .measure)
    }

    @Test func `hot moments keep their background cadence and share measurements`() {
        var sampling = ActivitySampling()
        #expect(sampling.request(at: start, visible: false, recording: true) == .baseline)
        #expect(sampling.request(at: start + 9, visible: false, recording: true) == .wait)
        #expect(sampling.request(at: start + 11, visible: false, recording: true) == .measure)
        #expect(sampling.canReuse(at: start + 12, refreshInterval: 2))
        #expect(sampling.request(at: start + 13, visible: true, recording: true) == .measure)
        #expect(sampling.request(at: start + 14, visible: false, recording: true) == .wait)
    }
}
