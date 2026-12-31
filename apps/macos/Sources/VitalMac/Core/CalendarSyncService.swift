import AppKit
import EventKit
import Foundation

/// Native macOS EventKit reader matching `apps/desktop/src-tauri/src/calendar.m`
/// and `packages/dto/src/calendar-sync.ts` (8-day window, 200-event cap, `mac:` keys, cross-midnight safety).
@MainActor
final class CalendarSyncService {
    enum AuthState: String {
        case authorized
        case notDetermined
        case denied
        case restricted

        var displayText: String {
            switch self {
            case .authorized: return "已授权读取日历"
            case .notDetermined: return "尚未请求权限"
            case .denied: return "已拒绝（需在系统设置中开启）"
            case .restricted: return "受系统限制"
            }
        }
    }

    private let store = EKEventStore()

    var authorizationState: AuthState {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .fullAccess, .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .restricted:
            return .restricted
        case .denied, .writeOnly:
            return .denied
        @unknown default:
            return .denied
        }
    }

    func requestFullAccess() async -> Bool {
        if authorizationState == .authorized { return true }
        if authorizationState != .notDetermined { return false }
        return await withCheckedContinuation { continuation in
            store.requestFullAccessToEvents { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    func openSystemCalendarPrivacySettings() {
        let urlString = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars"
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    /// Reads events overlapping `[todayStart, todayStart + 8 days)` up to 200 entries.
    /// Returns `nil` when event count exceeds 200 (matches Harmony/Web safety guard against accidental pruning).
    func readSyncPayload(now: Date = Date(), calendar: Calendar = .current) throws -> DeviceCalendarSyncPayload? {
        guard authorizationState == .authorized else {
            throw VitalError.calendarDenied
        }
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: VitalProtocol.calendarSyncDays, to: start) else {
            return nil
        }

        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let matched = store.events(matching: predicate).sorted { lhs, rhs in
            (lhs.startDate ?? .distantPast) < (rhs.startDate ?? .distantPast)
        }

        // Guard: if the system calendar has >200 events in 8 days, skip committing a partial snapshot
        // so the server never prunes valid mirror tasks outside the cap.
        if matched.count > VitalProtocol.calendarEventCap {
            return nil
        }

        var rows: [DeviceCalendarEventPayload] = []
        var seenKeys = Set<String>()
        for event in matched {
            let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, let eventStart = event.startDate else { continue }
            let recurring = event.hasRecurrenceRules || event.isDetached
            let dayDate = event.occurrenceDate ?? eventStart
            guard let key = VitalProtocol.makeCalendarKey(
                externalIdentifier: event.calendarItemExternalIdentifier,
                eventIdentifier: event.eventIdentifier,
                isRecurring: recurring,
                occurrenceDate: dayDate,
                calendar: calendar
            ) else { continue }
            guard !seenKeys.contains(key) else { continue }
            seenKeys.insert(key)

            let startISO = VitalDate.formatISO(eventStart)
            var endISO: String? = nil
            if let eventEnd = event.endDate, eventEnd > eventStart {
                endISO = VitalDate.formatISO(eventEnd)
            }
            rows.append(DeviceCalendarEventPayload(
                key: key,
                title: String(title.prefix(500)),
                start: startISO,
                end: endISO,
                allDay: event.isAllDay
            ))
        }

        return DeviceCalendarSyncPayload(
            source: "mac",
            windowStart: VitalDate.formatISOUTC(start),
            windowEnd: VitalDate.formatISOUTC(end),
            events: rows
        )
    }
}
