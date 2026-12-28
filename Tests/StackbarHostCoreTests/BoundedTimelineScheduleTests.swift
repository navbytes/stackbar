#if canImport(StackbarUI) && os(macOS)
import Foundation
import SwiftUI
import XCTest
import StackbarProtocol
@testable import StackbarUI

@MainActor
final class BoundedTimelineScheduleTests: XCTestCase {
    private let base = Date(timeIntervalSinceReferenceDate: 1_000)

    func testStopsAtEndAndEmitsFinalTick() {
        let schedule = BoundedTimelineSchedule(end: base.addingTimeInterval(2.5), interval: 1.0, anchor: base)
        let entries = Array(schedule.entries(from: base, mode: .normal))
        XCTAssertEqual(entries, [
            base,
            base.addingTimeInterval(1.0),
            base.addingTimeInterval(2.0),
            base.addingTimeInterval(2.5),
        ])
    }

    func testAlignsToAnchorWhenStartedMidRange() {
        let anchor = base.addingTimeInterval(0.3)
        let schedule = BoundedTimelineSchedule(end: base.addingTimeInterval(3.3), interval: 1.0, anchor: anchor)
        let entries = Array(schedule.entries(from: base.addingTimeInterval(0.7), mode: .normal))
        let offsets = entries.map { $0.timeIntervalSince(base) }
        XCTAssertEqual(offsets.count, 4)
        for (actual, expected) in zip(offsets, [0.7, 1.3, 2.3, 3.3]) {
            XCTAssertEqual(actual, expected, accuracy: 1e-9)
        }
    }

    func testEmptyOnceAlreadyAtOrPastEnd() {
        let schedule = BoundedTimelineSchedule(end: base, interval: 1.0, anchor: base.addingTimeInterval(-10))
        XCTAssertTrue(Array(schedule.entries(from: base, mode: .normal)).isEmpty)
        XCTAssertTrue(Array(schedule.entries(from: base.addingTimeInterval(5), mode: .normal)).isEmpty)
    }

    func testLowFrequencyCapsCadenceAtOneSecond() {
        let schedule = BoundedTimelineSchedule(end: base.addingTimeInterval(3.0), interval: 0.25, anchor: base)
        let entries = Array(schedule.entries(from: base, mode: .lowFrequency))
        XCTAssertEqual(entries.map { $0.timeIntervalSince(base) }, [0.0, 1.0, 2.0, 3.0])
    }

    func testTimedFractionIntervalScalesWithDurationAndMinimum() {
        let short = TimeRange(start: base, end: base.addingTimeInterval(10))
        let medium = TimeRange(start: base, end: base.addingTimeInterval(60))
        let long = TimeRange(start: base, end: base.addingTimeInterval(1500))
        XCTAssertEqual(TimedFraction<EmptyView>.interval(for: short), 1.0 / 15, accuracy: 0.001)
        XCTAssertEqual(TimedFraction<EmptyView>.interval(for: medium), 0.25, accuracy: 0.001)
        XCTAssertEqual(TimedFraction<EmptyView>.interval(for: long), 1.0, accuracy: 0.001)
        XCTAssertEqual(TimedFraction<EmptyView>.interval(for: short, minimum: 1.0), 1.0, accuracy: 0.001)
    }
}
#endif
