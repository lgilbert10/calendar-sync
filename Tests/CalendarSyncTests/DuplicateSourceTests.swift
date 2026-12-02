import Testing
import Foundation
@testable import CalendarSync

@Suite struct DuplicateSourceTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ calendarID: String, _ eventID: String, title: String = "Board meeting") -> CalendarEventSnapshot {
        CalendarEventSnapshot(
            key: SourceKey(calendarID: calendarID, eventID: eventID, occurrence: start),
            calendarID: calendarID, title: title, start: start, end: start.addingTimeInterval(3600),
            isAllDay: false, location: nil, availability: .busy, isCancelled: false, isDeclined: false,
            isWorkingLocation: false, ownershipToken: nil
        )
    }

    private func creates(_ plan: ReconciliationPlan) -> [SourceKey] {
        plan.operations.compactMap { if case let .create(source, .unified, _) = $0 { source } else { nil } }
    }

    @Test func testSameMeetingInTwoSourcesIsCopiedOnce() {
        let plan = ReconciliationPlanner().plan(
            sources: [event("b-old", "1"), event("a-new", "2", title: " board meeting ")],
            sharingCalendarIDs: [], writableCalendarIDs: ["out"], unifiedCalendarID: "out", existing: [])
        #expect(creates(plan).map(\.calendarID) == ["a-new"])
        #expect(plan.skippedCount == 1)
    }

    @Test func testDifferentMeetingsAndSameCalendarRepeatsAreAllCopied() {
        let plan = ReconciliationPlanner().plan(
            sources: [event("a", "1"), event("a", "2"), event("b", "3", title: "Other")],
            sharingCalendarIDs: [], writableCalendarIDs: ["out"], unifiedCalendarID: "out", existing: [])
        #expect(creates(plan).count == 3)
    }

    @Test func testExistingDuplicateCopyIsRemoved() {
        let old = event("b-old", "1")
        let record = ManagedEventRecord(id: "rec", source: old.key, kind: .unified, destinationCalendarID: "out",
                                        representedStart: start, eventID: "copy", fingerprint: "x", updatedAt: start)
        let plan = ReconciliationPlanner().plan(
            sources: [old, event("a-new", "2")], sharingCalendarIDs: [], writableCalendarIDs: ["out"],
            unifiedCalendarID: "out", existing: [record], visibleOwnershipTokens: ["rec"])
        #expect(plan.operations.contains(.delete(recordID: "rec", source: old.key, kind: .unified, calendarID: "out")))
        #expect(creates(plan).map(\.calendarID) == ["a-new"])
    }
}
