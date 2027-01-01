import Foundation
import XCTest
@testable import VitalMac

final class CalendarSafetyTests: XCTestCase {
    func testUTCAndOffsetISOParsing() throws {
        let start = try XCTUnwrap(VitalDate.parseISO("2026-03-08T14:15:16Z"))
        let fractional = try XCTUnwrap(VitalDate.parseISO("2026-03-08T14:15:16.789Z"))
        let offset = try XCTUnwrap(VitalDate.parseISO("2026-03-08T10:15:16.789-04:00"))
        XCTAssertEqual(fractional.timeIntervalSince(start), 0.789, accuracy: 0.00001)
        XCTAssertEqual(fractional.timeIntervalSince(offset), 0, accuracy: 0.00001)
        XCTAssertNil(VitalDate.parseISO("invalidZ"))
    }

    func testCalendarConsentIsScopedAndInstallationPersists() throws {
        let suite = "CalendarSafetyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "vital.calendar.sync")
        let a = CalendarSyncPreferences(origin: "https://a.test", userId: "a", defaults: defaults)
        let b = CalendarSyncPreferences(origin: "https://a.test", userId: "b", defaults: defaults)
        let otherServer = CalendarSyncPreferences(origin: "https://b.test", userId: "a", defaults: defaults)
        XCTAssertFalse(a.enabled)
        a.enabled = true
        a.hasSavedSelection = true
        let restored = CalendarSyncPreferences(origin: "https://a.test", userId: "a", defaults: defaults)
        XCTAssertTrue(restored.enabled)
        XCTAssertTrue(restored.hasSavedSelection)
        XCTAssertNotNil(UUID(uuidString: a.installationId))
        XCTAssertEqual(restored.installationId, a.installationId)
        XCTAssertFalse(b.enabled)
        XCTAssertFalse(otherServer.enabled)
        XCTAssertNotEqual(a.installationId, b.installationId)
    }

    func testCalendarSelectionDistinguishesDefaultsExplicitClearAndPartialRead() throws {
        let work = CalendarSourceInfo(id: "work", title: "work", sourceTitle: "local", isSubscribed: false)
        let holidays = CalendarSourceInfo(id: "holidays", title: "holidays", sourceTitle: "feed", isSubscribed: true)
        XCTAssertEqual(try CalendarSelection.resolve(nil, from: [work, holidays]), ["work"])
        XCTAssertEqual(try CalendarSelection.resolve(["holidays"], from: [holidays]), ["holidays"])
        XCTAssertEqual(try CalendarSelection.resolve([], from: []), [])
        XCTAssertThrowsError(try CalendarSelection.resolve(nil, from: [holidays]))
        XCTAssertThrowsError(try CalendarSelection.resolve(["work"], from: []))
        XCTAssertThrowsError(try CalendarSelection.resolve(["work", "gone"], from: [work]))
    }

    func testUnreadableSelectionNeverBecomesUnrestricted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AccountStore(baseDirectory: root)
        let origin = "https://a.test"
        let dir = store.accountDirectory(origin: origin, userId: "a")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: "a"), .unrestricted)
        try Data("broken".utf8).write(to: dir.appendingPathComponent("selected-calendars.json"))
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: "a"), .unavailable)
        store.saveSelectedCalendarIds([], origin: origin, userId: "a")
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: "a"), .restricted([]))
    }

    private func event(_ id: String, _ start: String, _ end: String?, allDay: Bool = false) -> CalendarInstance {
        CalendarInstance(
            taskId: id, listId: "list", title: id, occurrenceAt: start, endsAt: end,
            habitId: nil, calendarKey: nil, isAllDay: allDay, status: .todo, priority: 0, pinned: false
        )
    }

    func testWeekLayoutOvernightAndExclusiveBoundariesThroughSpringForward() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let sunday = try XCTUnwrap(VitalDate.parseISO("2026-03-08T00:00:00-05:00"))
        let monday = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: sunday))
        let cache = ScheduleLayout.Cache()
        let events = [
            event("before", "2026-03-07T23:00:00-05:00", "2026-03-08T00:00:00-05:00"),
            event("overnight", "2026-03-07T23:40:00-05:00", "2026-03-08T00:30:00-05:00"),
            event("morning", "2026-03-08T09:00:00-04:00", nil),
            event("all", "2026-03-07T00:00:00-05:00", "2026-03-09T00:00:00-04:00", allDay: true),
            event("both", "2026-03-08T23:20:00-04:00", "2026-03-09T00:20:00-04:00"),
        ]
        let days = [sunday, monday]
        let result = cache.layout(events, days: days, calendar: calendar)
        XCTAssertEqual(result[0].end.timeIntervalSince(sunday), 23 * 3600)
        XCTAssertEqual(ScheduleLayout.dragInterval(from: sunday, minutes: 210, calendar: calendar), 150 * 60)
        XCTAssertEqual(result[0].allDay.map(\.taskId), ["all"])
        XCTAssertTrue(result[1].allDay.isEmpty)
        XCTAssertEqual(result[0].placements.map { $0.instance.taskId }, ["overnight", "morning", "both"])
        XCTAssertEqual(result[0].placements.map(\.topMinutes), [0, 540, 1400])
        XCTAssertEqual(result[1].placements.map { $0.instance.taskId }, ["both"])
        XCTAssertEqual(cache.layout(events, days: days, calendar: calendar)[0].placements, result[0].placements)
        XCTAssertEqual(cache.layout(events, days: [monday], calendar: calendar).count, 1)
        XCTAssertTrue(cache.layout([], days: days, calendar: calendar)[0].placements.isEmpty)
    }

    func testRepeatedHourUsesSeparateColumnsAndChangingTimeZoneInvalidatesCache() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let day = try XCTUnwrap(VitalDate.parseISO("2026-11-01T00:00:00-04:00"))
        let events = [
            event("first", "2026-11-01T01:10:00-04:00", "2026-11-01T01:40:00-04:00"),
            event("second", "2026-11-01T01:10:00-05:00", "2026-11-01T01:40:00-05:00"),
        ]
        let cache = ScheduleLayout.Cache()
        let result = cache.layout(events, days: [day], calendar: calendar)
        XCTAssertEqual(result[0].end.timeIntervalSince(day), 25 * 3600)
        XCTAssertEqual(result[0].placements.map(\.columnCount), [2, 2])
        XCTAssertEqual(result[0].placements.map(\.topMinutes), [70, 70])
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let utc = cache.layout(events, days: [day], calendar: calendar)
        XCTAssertEqual(utc[0].placements.map(\.columnCount), [1, 1])
        XCTAssertEqual(utc[0].placements.map(\.topMinutes), [310, 370])
    }
}
