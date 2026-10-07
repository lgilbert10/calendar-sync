import Testing
import Foundation
import EventKit
@testable import CalendarSync

@Suite @MainActor struct UnifiedDetailsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func source(details: SourceEventDetails = SourceEventDetails()) -> CalendarEventSnapshot {
        CalendarEventSnapshot(key: SourceKey(calendarID: "source", eventID: "meeting", occurrence: now),
                              calendarID: "source", title: "Planning", start: now, end: now.addingTimeInterval(3600),
                              isAllDay: false, location: "https://meet.example.com/room", availability: .busy,
                              isCancelled: false, isDeclined: false, isWorkingLocation: false, ownershipToken: nil,
                              details: details)
    }

    private var details: SourceEventDetails {
        SourceEventDetails(notes: "Discuss São Paulo plans.\nJoin: https://meet.example.com/planning",
                           url: URL(string: "https://meet.example.com/planning"),
                           organizer: "Alex <alex@example.com>",
                           attendees: ["Sam <sam@example.com> — Tentative", "Casey <casey@example.com> — Accepted"])
    }

    @Test func testSourceReadsDescriptionAndURLWithoutWriting() async {
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.notes = details.notes
        event.url = details.url
        let captured = EventRepository.sourceDetails(of: event)
        #expect(captured.notes == details.notes)
        #expect(captured.url == details.url)
        #expect(captured.attendees.isEmpty)
        #expect(captured.organizer == nil)
        #expect(event.eventIdentifier == nil)
    }

    @Test func testUnifiedCopiesDetailsAndRollbackCapturesThem() async throws {
        let store = EKEventStore()
        let calendar = EKCalendar(for: .event, eventStore: store)
        let repository = EventRepository(store: store)
        let event = try repository.preparedGeneratedEvent(source(details: details), kind: .unified,
                                                          to: calendar, recordID: "owned")
        let notes = try #require(event.notes)
        #expect(notes.hasPrefix(try #require(details.notes)))
        #expect(notes.contains("Source event URL: https://meet.example.com/planning"))
        #expect(notes.contains("Organizer: Alex <alex@example.com>"))
        #expect(notes.contains("Invitees (from source event):\nCasey <casey@example.com> — Accepted\nSam <sam@example.com> — Tentative"))
        #expect(event.location == source().location)
        #expect(event.url?.absoluteString == "calendarsync://owned")
        #expect(event.attendees?.isEmpty ?? true)
        #expect(event.alarms?.isEmpty == true)
        #expect(event.eventIdentifier == nil)
        let image = try repository.rollbackImage(of: event, recordID: "owned")
        let decoded = try JSONDecoder().decode(OwnedEventImage.self, from: JSONEncoder().encode(image))
        #expect(decoded.notes == notes)
        #expect(decoded.matches(image))
        event.notes = "Changed by user"
        #expect(!(try repository.rollbackImage(of: event, recordID: "owned")).matches(image))
    }

    @Test func testBlockersNeverIncludeSourceDetails() async throws {
        let store = EKEventStore()
        let calendar = EKCalendar(for: .event, eventStore: store)
        let event = try EventRepository(store: store).preparedGeneratedEvent(source(details: details), kind: .blocker,
                                                                           to: calendar, recordID: "blocker")
        #expect(event.title == "Busy")
        #expect(event.notes == nil)
        #expect(event.location == nil)
        #expect(event.url?.absoluteString == "calendarsync://blocker")
        #expect(event.attendees?.isEmpty ?? true)
        #expect(event.eventIdentifier == nil)
    }

    @Test func testUpdatingAndRemovingDetailsReplacesPreviousNotes() async throws {
        let store = EKEventStore()
        let calendar = EKCalendar(for: .event, eventStore: store)
        let repository = EventRepository(store: store)
        let event = try repository.preparedGeneratedEvent(source(details: details), kind: .unified,
                                                          to: calendar, recordID: "owned")
        let replacement = SourceEventDetails(notes: "New description", url: URL(string: "https://meet.example.com/new"))
        _ = try repository.preparedGeneratedEvent(source(details: replacement), kind: .unified,
                                                  to: calendar, recordID: "owned", existing: event)
        #expect(event.notes == replacement.unifiedNotes)
        _ = try repository.preparedGeneratedEvent(source(), kind: .unified,
                                                  to: calendar, recordID: "owned", existing: event)
        #expect(event.notes == nil)
        #expect(event.url?.host == "owned")
    }

    @Test func testEachDetailChangeRefreshesOnlyUnified() {
        let planner = ReconciliationPlanner()
        let original = source(details: details)
        let records = [GeneratedKind.unified, .blocker].map { kind in
            ManagedEventRecord(id: kind.rawValue, source: original.key, kind: kind,
                               destinationCalendarID: kind == .unified ? "output" : "other",
                               representedStart: now, eventID: "saved-\(kind.rawValue)",
                               fingerprint: planner.fingerprint(for: original, kind: kind), updatedAt: now)
        }
        var changedNotes = details; changedNotes.notes = "Updated description"
        var changedURL = details; changedURL.url = URL(string: "https://meet.example.com/new")
        var changedOrganizer = details; changedOrganizer.organizer = "New organizer"
        var changedInvitee = details; changedInvitee.attendees = ["Sam <sam@example.com> — Accepted"]
        for updatedDetails in [changedNotes, changedURL, changedOrganizer, changedInvitee, SourceEventDetails()] {
            let changed = source(details: updatedDetails)
            let plan = planner.plan(sources: [changed], sharingCalendarIDs: ["source", "other"],
                                    writableCalendarIDs: ["source", "other", "output"], unifiedCalendarID: "output",
                                    existing: records, visibleOwnershipTokens: Set(records.map(\.id)), now: now)
            #expect(plan.operations == [.update(recordID: "unified", source: changed.key, kind: .unified, calendarID: "output")])
        }
        var reordered = details
        reordered.attendees.reverse()
        #expect(planner.fingerprint(for: source(details: reordered), kind: .unified)
                == planner.fingerprint(for: original, kind: .unified))
        let retry = planner.plan(sources: [original], sharingCalendarIDs: ["source", "other"],
                                 writableCalendarIDs: ["source", "other", "output"], unifiedCalendarID: "output",
                                 existing: records, visibleOwnershipTokens: Set(records.map(\.id)), now: now)
        #expect(retry.mutationCount == 0)
    }

    @Test func testExistingCopiesRefreshAfterUpgrade() {
        let planner = ReconciliationPlanner()
        let event = source()
        let legacyFingerprint = ["unified", event.title, String(event.start.timeIntervalSince1970),
                                 String(event.end.timeIntervalSince1970), "false", event.location ?? "", "busy"]
            .joined(separator: "\u{1f}")
        let record = ManagedEventRecord(id: "owned", source: event.key, kind: .unified, destinationCalendarID: "output",
                                        representedStart: now, eventID: "saved", fingerprint: legacyFingerprint, updatedAt: now)
        let plan = planner.plan(sources: [event], sharingCalendarIDs: [], writableCalendarIDs: ["output"],
                                unifiedCalendarID: "output", existing: [record], visibleOwnershipTokens: ["owned"], now: now)
        #expect(plan.operations == [.update(recordID: "owned", source: event.key, kind: .unified, calendarID: "output")])
    }
}
