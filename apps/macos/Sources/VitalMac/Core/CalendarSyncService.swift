import AppKit
import CryptoKit
import EventKit
import Foundation

/// The old global switch cannot identify which user opted in. New accounts
/// (including upgrades) require explicit consent before uploading local events.
struct CalendarSyncPreferences {
    private let key: String
    let installationId: String
    private let defaults: UserDefaults?

    init(origin: String, userId: String, defaults: UserDefaults?) {
        let scope = Data("\(origin.lowercased())|\(userId)".utf8)
        let key = "vital.calendar.sync." + SHA256.hash(data: scope).map { String(format: "%02x", $0) }.joined()
        self.key = key
        self.defaults = defaults
        if let id = defaults?.string(forKey: key + ".installation"), UUID(uuidString: id) != nil {
            installationId = id
        } else {
            installationId = UUID().uuidString.lowercased()
            defaults?.set(installationId, forKey: key + ".installation")
        }
    }

    var hasSavedSelection: Bool {
        get { defaults?.bool(forKey: key + ".hasSelection") ?? false }
        nonmutating set { defaults?.set(newValue, forKey: key + ".hasSelection") }
    }

    var enabled: Bool {
        get { defaults?.bool(forKey: key) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: key) }
    }
}

enum CalendarReadError: LocalizedError {
    case noDefaultSources, missingSource, incomplete, tooMany

    var errorDescription: String? {
        switch self {
        case .noDefaultSources: return "没有可默认同步的日历，请在设置中选择日历源"
        case .missingSource: return "已选日历源暂不可用，请检查系统日历或重新选择日历源"
        case .incomplete: return "未能完整读取日程，已暂停本次同步"
        case .tooMany: return "8 天内日程超过 200 条，请在设置中勾选需要同步的日历源"
        }
    }
}

enum CalendarSelection {
    /// An explicit empty set clears this installation's mirrors. A default or
    /// partial read must never be mistaken for that explicit choice.
    static func resolve(_ selected: Set<String>?, from sources: [CalendarSourceInfo]) throws -> Set<String> {
        if let selected {
            guard selected.isSubset(of: sources.map(\.id)) else { throw CalendarReadError.missingSource }
            return selected
        }
        let ids = Set(sources.filter { !$0.isSubscribed }.map(\.id))
        guard !ids.isEmpty else { throw CalendarReadError.noDefaultSources }
        return ids
    }
}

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

    // TCC needs a main-queue request. Keep its store on the main actor and
    // confine the long-lived event reader and all EKEvent objects to queue.
    @MainActor private lazy var permissionStore = EKEventStore()

    @MainActor
    func requestFullAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            let once = OnceBoolResume(continuation)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
                once.resume(EKEventStore.authorizationStatus(for: .event) == .fullAccess)
            }
            permissionStore.requestFullAccessToEvents { granted, _ in
                guard granted else { once.resume(false); return }
                self.queue.async {
                    self.store?.reset()
                    once.resume(true)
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
        selectedCalendarIds: Set<String>,
        installationId: String,
        now: Date
    ) async throws -> DeviceCalendarSyncPayload {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let s = self.ensureStore()
                let calendar = Calendar.current
                let start = calendar.startOfDay(for: now)
                guard let end = calendar.date(byAdding: .day, value: VitalProtocol.calendarSyncDays, to: start) else {
                    continuation.resume(throwing: CalendarReadError.incomplete)
                    return
                }
                func payload(_ events: [DeviceCalendarEventPayload]) -> DeviceCalendarSyncPayload {
                    DeviceCalendarSyncPayload(
                        source: "mac-native",
                        installationId: installationId,
                        windowStart: VitalDate.formatISOUTC(start),
                        windowEnd: VitalDate.formatISOUTC(end),
                        events: events
                    )
                }
                if selectedCalendarIds.isEmpty {
                    continuation.resume(returning: payload([]))
                    return
                }

                let filteredCalendars = s.calendars(for: .event).filter { selectedCalendarIds.contains($0.calendarIdentifier) }
                guard selectedCalendarIds == Set(filteredCalendars.map(\.calendarIdentifier)) else {
                    continuation.resume(throwing: CalendarReadError.missingSource)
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
                    continuation.resume(throwing: CalendarReadError.tooMany)
                    return
                }

                var rows: [DeviceCalendarEventPayload] = []
                var byKey: [String: DeviceCalendarEventPayload] = [:]
                for event in matched {
                    let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty, let eventStart = event.startDate else {
                        continuation.resume(throwing: CalendarReadError.incomplete)
                        return
                    }
                    let recurring = event.hasRecurrenceRules || event.isDetached
                    let dayDate = event.occurrenceDate ?? eventStart
                    guard let key = VitalProtocol.makeCalendarKey(
                        externalIdentifier: event.calendarItemExternalIdentifier,
                        eventIdentifier: event.eventIdentifier,
                        isRecurring: recurring,
                        occurrenceDate: dayDate,
                        calendar: calendar
                    ) else {
                        continuation.resume(throwing: CalendarReadError.incomplete)
                        return
                    }

                    let startISO = VitalDate.formatISO(eventStart)
                    var endISO: String? = nil
                    if let eventEnd = event.endDate, eventEnd > eventStart {
                        endISO = VitalDate.formatISO(eventEnd)
                    }
                    let row = DeviceCalendarEventPayload(
                        key: key, title: String(title.prefix(500)), start: startISO,
                        end: endISO, allDay: event.isAllDay
                    )
                    // An invitation may appear identically on multiple calendars.
                    // Conflicting identities would make this snapshot ambiguous.
                    if let previous = byKey[key] {
                        if previous == row { continue }
                        continuation.resume(throwing: CalendarReadError.incomplete)
                        return
                    }
                    byKey[key] = row
                    rows.append(row)
                }

                guard selectedCalendarIds.isSubset(of: s.calendars(for: .event).map(\.calendarIdentifier)) else {
                    continuation.resume(throwing: CalendarReadError.missingSource)
                    return
                }
                continuation.resume(returning: payload(rows))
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
    // The observation owns its token for exactly the service's lifetime.
    // Its destructor can invalidate the token from any thread.
    private final class CalendarObservation {
        let token: NSObjectProtocol
        init(_ changed: @escaping @Sendable () -> Void) {
            token = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged, object: nil, queue: .main
            ) { _ in changed() }
        }
        deinit { NotificationCenter.default.removeObserver(token) }
    }
    private var changeObserver: CalendarObservation?
    var onCalendarStoreChanged: (() -> Void)?

    init() {
        changeObserver = CalendarObservation { [weak self] in
            Task { @MainActor in self?.onCalendarStoreChanged?() }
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

    func readSyncPayload(
        selectedCalendarIds: Set<String>,
        installationId: String,
        now: Date = Date()
    ) async throws -> DeviceCalendarSyncPayload {
        guard authorizationState == .authorized else { throw VitalError.calendarDenied }
        let snapshot = try await worker.readPayload(
            selectedCalendarIds: selectedCalendarIds, installationId: installationId, now: now
        )
        guard authorizationState == .authorized else { throw VitalError.calendarDenied }
        return snapshot
    }
}
