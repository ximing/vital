import AppKit
import EventKit
import Foundation

/// Native macOS EventKit reader matching `apps/desktop/src-tauri/src/calendar.m`
/// and `packages/dto/src/calendar-sync.ts`.
/// Permission dialogs run on MainActor; EventKit queries execute off the main thread.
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

    private let permissionStore = EKEventStore()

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
            permissionStore.requestFullAccessToEvents { granted, _ in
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

    func fetchAvailableCalendars() async -> [CalendarSourceInfo] {
        guard authorizationState == .authorized else { return [] }
        return await Task.detached(priority: .utility) {
            let store = EKEventStore()
            return store.calendars(for: .event)
                .map { cal in
                    CalendarSourceInfo(
                        id: cal.calendarIdentifier,
                        title: cal.title,
                        sourceTitle: cal.source?.title ?? "本地",
                        isSubscribed: cal.type == .subscription || cal.type == .birthday
                    )
                }
                .sorted { lhs, rhs in
                    if lhs.isSubscribed != rhs.isSubscribed { return !lhs.isSubscribed }
                    if lhs.sourceTitle != rhs.sourceTitle { return lhs.sourceTitle < rhs.sourceTitle }
                    return lhs.title < rhs.title
                }
        }.value
    }

    /// Reads events overlapping `[todayStart, todayStart + 8 days)` on a background thread.
    /// - Parameter selectedCalendarIds: When nil, includes all non-subscribed calendars (excludes holidays/birthdays by default).
    /// Returns `nil` when matched event count exceeds 200 to prevent server-side mirror pruning.
    func readSyncPayload(
        selectedCalendarIds: Set<String>? = nil,
        now: Date = Date()
    ) async throws -> DeviceCalendarSyncPayload? {
        guard authorizationState == .authorized else {
            throw VitalError.calendarDenied
        }
        return await Task.detached(priority: .utility) {
            let store = EKEventStore()
            let calendar = Calendar.current
            let start = calendar.startOfDay(for: now)
            guard let end = calendar.date(byAdding: .day, value: VitalProtocol.calendarSyncDays, to: start) else {
                return nil
            }

            let allCalendars = store.calendars(for: .event)
            let filteredCalendars: [EKCalendar]
            if let selectedCalendarIds {
                filteredCalendars = allCalendars.filter { selectedCalendarIds.contains($0.calendarIdentifier) }
            } else {
                let nonSubscribed = allCalendars.filter { $0.type != .subscription && $0.type != .birthday }
                filteredCalendars = nonSubscribed.isEmpty ? allCalendars : nonSubscribed
            }

            if filteredCalendars.isEmpty {
                return DeviceCalendarSyncPayload(
                    source: "mac",
                    windowStart: VitalDate.formatISOUTC(start),
                    windowEnd: VitalDate.formatISOUTC(end),
                    events: []
                )
            }

            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: filteredCalendars)
            let matched = store.events(matching: predicate).sorted { lhs, rhs in
                (lhs.startDate ?? .distantPast) < (rhs.startDate ?? .distantPast)
            }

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
        }.value
    }
}
