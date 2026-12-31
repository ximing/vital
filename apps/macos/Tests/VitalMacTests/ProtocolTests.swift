import Foundation
import XCTest
@testable import VitalMac

final class ProtocolTests: XCTestCase {
    func testOriginNormalization() throws {
        XCTAssertEqual(try VitalProtocol.normalizedOrigin(""), "https://vital.aimo.plus")
        XCTAssertEqual(try VitalProtocol.normalizedOrigin("vital.aimo.plus/"), "https://vital.aimo.plus")
        XCTAssertEqual(try VitalProtocol.normalizedOrigin("https://vital.aimo.plus/today?x=1"), "https://vital.aimo.plus")
        XCTAssertEqual(try VitalProtocol.normalizedOrigin("http://localhost:3010/"), "http://localhost:3010")
        XCTAssertThrowsError(try VitalProtocol.normalizedOrigin("ftp://example.com"))
    }

    func testWebSocketURLConversion() throws {
        XCTAssertEqual(
            try VitalProtocol.webSocketURL(origin: "https://vital.aimo.plus").absoluteString,
            "wss://vital.aimo.plus/api/v1/sync/events"
        )
        XCTAssertEqual(
            try VitalProtocol.webSocketURL(origin: "http://127.0.0.1:3010").absoluteString,
            "ws://127.0.0.1:3010/api/v1/sync/events"
        )
    }

    func testOidcCodeExtractionUsesVitalScheme() {
        let valid = URL(string: "vital://auth/callback?code=12345678")!
        XCTAssertEqual(VitalProtocol.extractOidcCode(from: valid), "12345678")

        let wrongScheme = URL(string: "aimomac://auth/callback?code=12345678")!
        XCTAssertNil(VitalProtocol.extractOidcCode(from: wrongScheme))

        let shortCode = URL(string: "vital://auth/callback?code=1234")!
        XCTAssertNil(VitalProtocol.extractOidcCode(from: shortCode))

        let failed = URL(string: "vital://auth/callback?error=oidc_failed")!
        XCTAssertNil(VitalProtocol.extractOidcCode(from: failed))
    }

    func testVersionComparison() {
        XCTAssertTrue(VitalProtocol.isVersionNewer(latest: "v0.34.8", current: "0.34.7"))
        XCTAssertTrue(VitalProtocol.isVersionNewer(latest: "1.0.0", current: "0.99.9"))
        XCTAssertFalse(VitalProtocol.isVersionNewer(latest: "v0.34.7", current: "0.34.7"))
        XCTAssertFalse(VitalProtocol.isVersionNewer(latest: "0.34.6", current: "0.34.7"))
    }

    func testCalendarKeyGenerationAndLengthBudget() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 10, minute: 0))!

        let single = VitalProtocol.makeCalendarKey(
            externalIdentifier: "ext-123",
            eventIdentifier: "evt-999",
            isRecurring: false,
            occurrenceDate: date,
            calendar: cal
        )
        XCTAssertEqual(single, "mac:ext-123")

        let recurring = VitalProtocol.makeCalendarKey(
            externalIdentifier: "ext-123",
            eventIdentifier: "evt-999",
            isRecurring: true,
            occurrenceDate: date,
            calendar: cal
        )
        XCTAssertEqual(recurring, "mac:ext-123:2026-12-31")

        let longId = String(repeating: "a", count: 260)
        let bounded = VitalProtocol.makeCalendarKey(
            externalIdentifier: longId,
            eventIdentifier: nil,
            isRecurring: true,
            occurrenceDate: date,
            calendar: cal
        )
        XCTAssertNotNil(bounded)
        XCTAssertEqual(bounded?.count, 200)
        XCTAssertTrue(bounded?.hasPrefix("mac:") == true)
        XCTAssertTrue(bounded?.hasSuffix(":2026-12-31") == true)
    }

    func testRouteParsing() {
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "/todos/lists/list-1?task=task-9"),
            .todos(listId: "list-1", taskId: "task-9")
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "https://vital.aimo.plus/inbox/inb-42"),
            .inbox(itemId: "inb-42")
        )
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "/reports/rep-7"), .reports(reportId: "rep-7"))
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "/schedule"), .schedule)
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "/habits"), .habits)
    }

    func testWidgetPlacementFallbackOnRemovedMonitor() {
        let primary = CGRect(x: 0, y: 0, width: 1512, height: 940)
        let offscreen = "2800 400 336 296"
        let resolved = VitalWidgetPlacement.resolveFrame(saved: offscreen, screens: [primary])
        XCTAssertTrue(primary.contains(resolved))

        let validSaved = "100 120 336 296"
        let kept = VitalWidgetPlacement.resolveFrame(saved: validSaved, screens: [primary])
        XCTAssertEqual(kept.origin.x, 100)
        XCTAssertEqual(kept.origin.y, 120)
    }
}
