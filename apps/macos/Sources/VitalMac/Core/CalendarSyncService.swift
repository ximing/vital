import AppKit
import CryptoKit
import EventKit
import Foundation

/// Serialized EventKit worker holding a single lazily-created `EKEventStore`
/// to avoid per-minute XPC churn against `calaccessd`.
private final class EventKitWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "plus.aimo.vital.mac.eventkit", qos: .utility)
    private var store: EKEventStore?

    private func ensureStore() -> EKEventStore {
        if let store { return store }
        let s = EKEventStore()
        self.store = s
        return s
    }

    private final class OnceBoolResume: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private let continuation: CheckedContinuation<Bool, Never>

        init(_ continuation: CheckedContinuation<Bool, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: Bool) {
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            resumed = true
            lock.unlock()
            continuation.resume(returning: value)
        }
    }

    func requestFullAccess() async -> Bool {
        // Must invoke TCC permission request on the main queue on macOS (matching apps/desktop/src-tauri/src/calendar.m),
        // otherwise macOS may suppress the dialog and never fire the completion handler.
        await withCheckedContinuation { continuation in
            let once = OnceBoolResume(continuation)

            // 30s safeguard so a stalled TCC prompt can never permanently deadlock `syncingCalendar`
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
                once.resume(EKEventStore.authorizationStatus(for: .event) == .fullAccess)
            }

            self.queue.async {
                let s = self.ensureStore()
                DispatchQueue.main.async {
                    s.requestFullAccessToEvents { granted, _ in
                        if granted {
                            // Reset store on our serialized worker queue so calendars populate immediately
                            self.queue.async {
                                self.store?.reset()
                                once.resume(true)
                            }
                        } else {
                            once.resume(false)
                        }
                    }
                }
            }
        }
    }

    func fetchCalendars() async -> [CalendarSourceInfo] {
        await withCheckedContinuation { continuation in
            queue.async {
                let s = self.ensureStore()
                let list = s.calendars(for: .event)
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
                continuation.resume(returning: list)
            }
        }
    }

    func readPayload(
        selectedCalendarIds: Set<String>?,
        now: Date
    ) async -> DeviceCalendarSyncPayload? {
        await withCheckedContinuation { continuation in
            queue.async {
                let s = self.ensureStore()
                let calendar = Calendar.current
                let start = calendar.startOfDay(for: now)
                guard let end = calendar.date(byAdding: .day, value: VitalProtocol.calendarSyncDays, to: start) else {
                    continuation.resume(returning: nil)
                    return
                }

                let allCalendars = s.calendars(for: .event)
                let filteredCalendars: [EKCalendar]
                if let selectedCalendarIds {
                    filteredCalendars = allCalendars.filter { selectedCalendarIds.contains($0.calendarIdentifier) }
                } else {
                    let nonSubscribed = allCalendars.filter { $0.type != .subscription && $0.type != .birthday }
                    filteredCalendars = nonSubscribed.isEmpty ? allCalendars : nonSubscribed
                }

                if filteredCalendars.isEmpty {
                    continuation.resume(returning: DeviceCalendarSyncPayload(
                        source: "mac",
                        windowStart: VitalDate.formatISOUTC(start),
                        windowEnd: VitalDate.formatISOUTC(end),
                        events: []
                    ))
                    return
                }

                let predicate = s.predicateForEvents(withStart: start, end: end, calendars: filteredCalendars)
                let matched = s.events(matching: predicate).sorted { lhs, rhs in
                    let ls = lhs.startDate ?? .distantPast
                    let rs = rhs.startDate ?? .distantPast
                    if ls != rs { return ls < rs }
                    let le = lhs.endDate ?? .distantPast
                    let re = rhs.endDate ?? .distantPast
                    if le != re { return le < re }
                    let lt = lhs.title ?? ""
                    let rt = rhs.title ?? ""
                    if lt != rt { return lt < rt }
                    return (lhs.eventIdentifier ?? "") < (rhs.eventIdentifier ?? "")
                }

                if matched.count > VitalProtocol.calendarEventCap {
                    continuation.resume(returning: nil)
                    return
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

                continuation.resume(returning: DeviceCalendarSyncPayload(
                    source: "mac",
                    windowStart: VitalDate.formatISOUTC(start),
                    windowEnd: VitalDate.formatISOUTC(end),
                    events: rows
                ))
            }
        }
    }
}

/// Native macOS EventKit reader matching `apps/desktop/src-tauri/src/calendar.m`
/// and `packages/dto/src/calendar-sync.ts`.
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

    private let worker = EventKitWorker()
    private var lastSyncedDigest: String?
    private var changeObserver: NSObjectProtocol?
    var onCalendarStoreChanged: (() -> Void)?

    init() {
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onCalendarStoreChanged?()
            }
        }
    }

    deinit {
        if let obs = changeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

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

    func resetSyncDigest() {
        lastSyncedDigest = nil
    }

    func payloadDigest(_ payload: DeviceCalendarSyncPayload) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(payload) else { return UUID().uuidString }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func isPayloadUnchanged(_ payload: DeviceCalendarSyncPayload) -> Bool {
        guard let lastSyncedDigest else { return false }
        return payloadDigest(payload) == lastSyncedDigest
    }

    func markPayloadSynced(_ payload: DeviceCalendarSyncPayload) {
        lastSyncedDigest = payloadDigest(payload)
    }

    func requestFullAccess() async -> Bool {
        if authorizationState == .authorized { return true }
        if authorizationState != .notDetermined { return false }
        return await worker.requestFullAccess()
    }

    func openSystemCalendarPrivacySettings() {
        let urlString = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars"
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    /// Matches Tauri desktop: triggers the EventKit TCC entry first when `.notDetermined`
    /// so Vital actually appears inside System Settings -> Privacy & Security -> Calendars.
    @discardableResult
    func openSystemCalendarPrivacySettingsEnsuringEntry() async -> Bool {
        if authorizationState == .notDetermined {
            let granted = await requestFullAccess()
            if granted { return true }
        }
        if authorizationState != .authorized {
            openSystemCalendarPrivacySettings()
            return false
        }
        return true
    }

    func fetchAvailableCalendars() async -> [CalendarSourceInfo] {
        guard authorizationState == .authorized else { return [] }
        return await worker.fetchCalendars()
    }

    /// Reads events overlapping `[todayStart, todayStart + 8 days)` on a dedicated background worker.
    /// Returns `nil` when matched event count exceeds 200 to prevent server-side mirror pruning.
    func readSyncPayload(
        selectedCalendarIds: Set<String>? = nil,
        now: Date = Date()
    ) async throws -> DeviceCalendarSyncPayload? {
        guard authorizationState == .authorized else {
            throw VitalError.calendarDenied
        }
        return await worker.readPayload(selectedCalendarIds: selectedCalendarIds, now: now)
    }
}
