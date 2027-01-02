import Foundation
import Security

enum VitalProtocol {
    static let defaultOrigin = "https://vital.aimo.plus"
    static let urlScheme = "vital"
    static let githubRepo = "ximing/vital"
    static let bundleIdentifier = "plus.aimo.vital.mac"
    static let calendarSyncDays = 8
    static let calendarEventCap = 200

    static func isLoopbackHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased()
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    static func isValidEntityId(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw != ".", raw != "..", raw.utf8.count <= 128 else {
            return false
        }
        for byte in raw.utf8 {
            let isUpper = byte >= 0x41 && byte <= 0x5A // A-Z
            let isLower = byte >= 0x61 && byte <= 0x7A // a-z
            let isDigit = byte >= 0x30 && byte <= 0x39 // 0-9
            let isSymbol = byte == 0x5F || byte == 0x2D // _ or -
            if !(isUpper || isLower || isDigit || isSymbol) {
                return false
            }
        }
        return true
    }

    static func isValidListId(_ raw: String) -> Bool {
        if isValidEntityId(raw) {
            return true
        }
        guard raw.hasPrefix("smart:"), raw.utf8.count <= 128 else {
            return false
        }
        let suffix = raw.dropFirst("smart:".count)
        guard !suffix.isEmpty else { return false }
        for byte in suffix.utf8 {
            let isLower = byte >= 0x61 && byte <= 0x7A // a-z
            let isDigit = byte >= 0x30 && byte <= 0x39 // 0-9
            let isSymbol = byte == 0x5F || byte == 0x2D // _ or -
            if !(isLower || isDigit || isSymbol) {
                return false
            }
        }
        return true
    }

    static func normalizedOrigin(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultOrigin }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = components.host, !host.isEmpty else {
            throw VitalError.invalidURL
        }
        if scheme == "http" && !isLoopbackHost(host) {
            throw VitalError.invalidURL
        }
        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.path = ""
        components.query = nil
        components.fragment = nil
        guard let url = components.url else { throw VitalError.invalidURL }
        return url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func normalizedWebURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let withScheme: String
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            withScheme = trimmed
        } else if !trimmed.contains("://") && !trimmed.contains(" ") && trimmed.contains(".") {
            withScheme = "https://\(trimmed)"
        } else {
            return nil
        }
        return externalSafeURL(withScheme)?.absoluteString
    }

    static func normalizedHHMM(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = VitalDate.normalizeHHMM(raw)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]), (0...23).contains(h),
              let m = Int(parts[1]), (0...59).contains(m) else {
            return nil
        }
        return String(format: "%02d:%02d", h, m)
    }

    static func webSocketURL(origin: String) throws -> URL {
        let clean = try normalizedOrigin(origin)
        var components = URLComponents(string: "\(clean)/api/v1/sync/events")
        if components?.scheme == "https" {
            components?.scheme = "wss"
        } else if components?.scheme == "http" {
            components?.scheme = "ws"
        }
        guard let url = components?.url else { throw VitalError.invalidURL }
        return url
    }

    /// Extracts the 8-digit one-time handoff code from `vital://auth/callback?code=12345678`.
    static func extractOidcCode(from url: URL) -> String? {
        guard url.scheme?.lowercased() == urlScheme else { return nil }
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        let isCallback = (host == "auth" && path == "/callback") || path == "/auth/callback"
        guard isCallback,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value else {
            return nil
        }
        guard code.range(of: #"^[0-9]{8}\z"#, options: .regularExpression) != nil else {
            return nil
        }
        return code
    }

    static func externalSafeURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https" || scheme == "mailto") else {
            return nil
        }
        if scheme != "mailto", (url.host ?? "").isEmpty { return nil }
        return url
    }

    /// Builds a deterministic macOS calendar mirror key matching `apps/desktop/src-tauri/src/calendar.m`.
    static func makeCalendarKey(
        externalIdentifier: String?,
        eventIdentifier: String?,
        isRecurring: Bool,
        occurrenceDate: Date?,
        calendar: Calendar = .current
    ) -> String? {
        var stable = (externalIdentifier?.isEmpty == false ? externalIdentifier : eventIdentifier) ?? ""
        guard !stable.isEmpty else { return nil }
        var suffix = ""
        if isRecurring {
            guard let dayDate = occurrenceDate else { return nil }
            let parts = calendar.dateComponents([.year, .month, .day], from: dayDate)
            guard let y = parts.year, let m = parts.month, let d = parts.day else { return nil }
            suffix = String(format: ":%04d-%02d-%02d", y, m, d)
        }
        let head = "mac:"
        let budget = 200 - head.count - suffix.count
        guard budget > 0 else { return nil }
        if stable.count > budget {
            stable = String(stable.prefix(budget))
        }
        return head + stable + suffix
    }

    /// Appends a deterministic disambiguator suffix to a calendar mirror key while preserving the 200-char budget.
    static func disambiguatedCalendarKey(_ baseKey: String, disambiguator: String) -> String {
        let suffix = ":\(disambiguator)"
        let budget = 200 - suffix.count
        guard budget > 0 else { return String(baseKey.prefix(200)) }
        if baseKey.count > budget {
            return String(baseKey.prefix(budget)) + suffix
        }
        return baseKey + suffix
    }

    /// Returns true if `latest` is strictly newer than `current` (semver `v0.34.7` / `0.34.7`).
    static func isVersionNewer(latest: String, current: String) -> Bool {
        func parse(_ s: String) -> [Int] {
            let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
                .split(separator: "-").first.map(String.init) ?? ""
            return clean.split(separator: ".").compactMap { Int($0) }
        }
        let a = parse(latest)
        let b = parse(current)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }

    /// Converts a `vital://` deep-link URL into a normalized app route path + query (e.g. `vital://todos?task=1` -> `/todos?task=1`).
    static func routePath(fromVitalURL url: URL) -> String {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = components?.encodedHost ?? url.host ?? ""
        let rawPath = components?.percentEncodedPath ?? url.path
        var path = ""
        if !host.isEmpty {
            path += "/\(host)"
        }
        if !rawPath.isEmpty {
            path += rawPath.hasPrefix("/") ? rawPath : "/\(rawPath)"
        }
        if path.isEmpty {
            path = "/"
        }
        if let query = components?.percentEncodedQuery ?? url.query, !query.isEmpty {
            path += "?\(query)"
        }
        return path
    }

    /// Parses a `vital://` URL string into a normalized app route path + query, or `nil` if not a valid `vital://` URL.
    static func routePath(fromVitalURLString raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("\(urlScheme)://"),
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == urlScheme else {
            return nil
        }
        return routePath(fromVitalURL: url)
    }

    /// Parse notification/deeplink app paths like `/todos/lists/<id>?task=<taskId>`,
    /// `/today/threads/<id>`, `/inbox/<id>`, or `vital://todos?task=<taskId>`.
    enum AppRoute: Equatable {
        case today
        case outcome(id: String)
        case todos(listId: String?, taskId: String?)
        case schedule
        case inbox(itemId: String?)
        case habits
        case reports(reportId: String?)
    }

    static func parseAppRoute(from raw: String) -> AppRoute {
        var pathAndQuery = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let vitalPath = routePath(fromVitalURLString: pathAndQuery) {
            pathAndQuery = vitalPath
        } else if let url = URL(string: pathAndQuery), let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https") {
            let urlComp = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let encodedPath = urlComp?.percentEncodedPath ?? url.path
            let encodedQuery = urlComp?.percentEncodedQuery ?? url.query
            pathAndQuery = encodedPath + (encodedQuery.map { $0.isEmpty ? "" : "?\($0)" } ?? "")
        }
        if !pathAndQuery.hasPrefix("/") { pathAndQuery = "/" + pathAndQuery }
        guard let comp = URLComponents(string: "https://vital.local" + pathAndQuery) else {
            return .today
        }
        let rawSegments = comp.percentEncodedPath.split(separator: "/").map(String.init)
        guard let first = rawSegments.first?.removingPercentEncoding?.lowercased() else { return .today }
        let queryTask = comp.queryItems?
            .first(where: { $0.name == "task" })?
            .value
            .flatMap { isValidEntityId($0) ? $0 : nil }

        func decodedSegment(at index: Int) -> String? {
            guard index < rawSegments.count else { return nil }
            return rawSegments[index].removingPercentEncoding
        }

        switch first {
        case "today":
            if decodedSegment(at: 1)?.lowercased() == "threads",
               let outcomeId = decodedSegment(at: 2),
               isValidEntityId(outcomeId) {
                return .outcome(id: outcomeId)
            }
            return .today
        case "todos":
            if decodedSegment(at: 1)?.lowercased() == "lists" {
                let listId = decodedSegment(at: 2).flatMap { isValidListId($0) ? $0 : nil }
                return .todos(listId: listId, taskId: queryTask)
            }
            return .todos(listId: nil, taskId: queryTask)
        case "schedule":
            return .schedule
        case "inbox":
            if let segment = decodedSegment(at: 1), segment.lowercased() != "jobs" {
                return .inbox(itemId: isValidEntityId(segment) ? segment : nil)
            }
            return .inbox(itemId: nil)
        case "habits":
            return .habits
        case "reports":
            let reportId = decodedSegment(at: 1).flatMap { isValidEntityId($0) ? $0 : nil }
            return .reports(reportId: reportId)
        default:
            return .today
        }
    }
}

enum VitalDate {
    private static let lock = NSLock()

    private final class CalendarCache: @unchecked Sendable {
        private let lock = NSLock()
        private var byIdentifier: [String: Calendar] = [:]

        func gregorianCalendar(in timeZone: TimeZone) -> Calendar {
            let key = timeZone.identifier
            lock.lock()
            defer { lock.unlock() }
            if let cached = byIdentifier[key], cached.timeZone == timeZone {
                return cached
            }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            if byIdentifier.count >= 64 {
                byIdentifier.removeAll(keepingCapacity: true)
            }
            byIdentifier[key] = cal
            return cal
        }
    }

    private static let calendarCache = CalendarCache()

    static func gregorianCalendar(in timeZone: TimeZone) -> Calendar {
        calendarCache.gregorianCalendar(in: timeZone)
    }

    // ISO8601DateFormatter is mutable and not Sendable. All access stays
    // behind a private lock, separate from the day/header formatters.
    private final class ISOFormatters: @unchecked Sendable {
        private let lock = NSLock()
        private let isoWithFrac: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()

        private let isoPlain: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()

        private let isoLocalWriter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()

        private let isoUTCWriter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            f.timeZone = TimeZone(secondsFromGMT: 0)
            return f
        }()

        func parseISO(_ raw: String?) -> Date? {
            guard let raw, !raw.isEmpty else { return nil }
            lock.lock()
            defer { lock.unlock() }
            if raw.contains(".") {
                return isoWithFrac.date(from: raw) ?? isoPlain.date(from: raw)
            }
            return isoPlain.date(from: raw) ?? isoWithFrac.date(from: raw)
        }

        func formatISO(_ date: Date, timeZone: TimeZone = .current) -> String {
            lock.lock()
            defer { lock.unlock() }
            if isoLocalWriter.timeZone != timeZone {
                isoLocalWriter.timeZone = timeZone
            }
            return isoLocalWriter.string(from: date)
        }

        func formatISOUTC(_ date: Date) -> String {
            lock.lock()
            defer { lock.unlock() }
            return isoUTCWriter.string(from: date)
        }
    }

    private static let iso = ISOFormatters()

    private static let utcSeconds = Date.ISO8601FormatStyle()
    private static let utcMilliseconds = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func parseISO(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        // The API normally sends canonical UTC instants. Parse these without
        // contending for a mutable formatter. Retain offset and legacy parsing.
        if raw.hasSuffix("Z") {
            let style = raw.contains(".") ? utcMilliseconds : utcSeconds
            if let date = try? style.parse(raw) { return date }
        }
        return iso.parseISO(raw)
    }
    static func formatISO(_ date: Date, timeZone: TimeZone = .current) -> String {
        iso.formatISO(date, timeZone: timeZone)
    }
    static func formatISOUTC(_ date: Date) -> String { iso.formatISOUTC(date) }

    private static let ymdFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f
    }()

    private static let shortDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    private static let fullDateHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    private static let dayHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "E M/d"
        return f
    }()

    static func ymd(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        lock.lock()
        defer { lock.unlock() }
        if ymdFormatter.timeZone != timeZone {
            ymdFormatter.timeZone = timeZone
        }
        return ymdFormatter.string(from: date)
    }

    static func parseYMD(_ raw: String, timeZone: TimeZone = .current) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if ymdFormatter.timeZone != timeZone {
            ymdFormatter.timeZone = timeZone
        }
        return ymdFormatter.date(from: raw)
    }

    static func shortTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        lock.lock()
        defer { lock.unlock() }
        if shortTimeFormatter.timeZone != timeZone { shortTimeFormatter.timeZone = timeZone }
        return shortTimeFormatter.string(from: date)
    }

    static func shortDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        lock.lock()
        defer { lock.unlock() }
        if shortDateFormatter.timeZone != timeZone { shortDateFormatter.timeZone = timeZone }
        return shortDateFormatter.string(from: date)
    }

    static func shortDateTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        lock.lock()
        defer { lock.unlock() }
        if shortDateTimeFormatter.timeZone != timeZone { shortDateTimeFormatter.timeZone = timeZone }
        return shortDateTimeFormatter.string(from: date)
    }

    static func fullHeader(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        lock.lock()
        defer { lock.unlock() }
        if fullDateHeaderFormatter.timeZone != timeZone { fullDateHeaderFormatter.timeZone = timeZone }
        return fullDateHeaderFormatter.string(from: date)
    }

    static func dayHeader(_ date: Date, timeZone: TimeZone = .current) -> String {
        lock.lock()
        defer { lock.unlock() }
        if dayHeaderFormatter.timeZone != timeZone { dayHeaderFormatter.timeZone = timeZone }
        return dayHeaderFormatter.string(from: date)
    }

    /// Formats a report period where server `periodEnd` is exclusive (`[start, end)`).
    static func displayReportPeriod(start: String, end: String) -> String {
        guard let startDate = parseYMD(start), let endDate = parseYMD(end) else {
            return start == end ? start : "\(start) ~ \(end)"
        }
        let cal = gregorianCalendar(in: .current)
        if let inclusiveEnd = cal.date(byAdding: .day, value: -1, to: endDate), inclusiveEnd >= startDate {
            let endStr = ymd(inclusiveEnd)
            return endStr == start ? start : "\(start) ~ \(endStr)"
        }
        return start == end ? start : "\(start) ~ \(end)"
    }

    /// Compares two timestamps at minute granularity (ignoring seconds) so 1-minute user tweaks
    /// against timestamps carrying non-zero seconds are never falsely treated as unchanged.
    static func sameMinute(_ lhs: Date, _ rhs: Date, timeZone: TimeZone = .current) -> Bool {
        let cal = gregorianCalendar(in: timeZone)
        let a = cal.dateComponents([.year, .month, .day, .hour, .minute], from: lhs)
        let b = cal.dateComponents([.year, .month, .day, .hour, .minute], from: rhs)
        return a.year == b.year && a.month == b.month && a.day == b.day && a.hour == b.hour && a.minute == b.minute
    }

    /// Normalizes HH:mm input by trimming whitespace and replacing full-width Chinese colons (`：`).
    static func normalizeHHMM(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":")
    }

    /// Computes the YYYY-MM-DD of the first day of the week containing `date`, matching `weekStartsOn` (0=Sun, 1=Mon).
    /// Immune to cross-year week number splits (e.g., Dec 28 W53 vs Jan 1 W1).
    static func startOfWeekYMD(for date: Date, weekStartsOn: Int, timeZone: TimeZone) -> String {
        let cal = gregorianCalendar(in: timeZone)
        let targetFirstWeekday = (weekStartsOn == 0) ? 1 : 2 // Calendar: 1 = Sunday, 2 = Monday
        let weekday = cal.component(.weekday, from: date)
        let diff = (weekday - targetFirstWeekday + 7) % 7
        let dayStart = cal.startOfDay(for: date)
        let weekStart = cal.date(byAdding: .day, value: -diff, to: dayStart) ?? dayStart
        return ymd(weekStart, timeZone: timeZone)
    }

    /// Computes `[today - (count - 1) ... today]` YMD strings using one cached formatter pass.
    static func recentYMDs(count: Int, now: Date = Date(), timeZone: TimeZone = .current) -> [String] {
        let cal = gregorianCalendar(in: timeZone)
        let today = cal.startOfDay(for: now)
        return (0..<max(0, count)).reversed().compactMap { offset in
            cal.date(byAdding: .day, value: -offset, to: today).map { ymd($0, timeZone: timeZone) }
        }
    }

    struct DueLabel: Equatable, Sendable {
        let text: String
        let overdue: Bool
    }

    static func relativeDueLabel(
        date: Date,
        isAllDay: Bool,
        now: Date = Date(),
        calendar: Calendar,
        todayStart: Date,
        timeZone: TimeZone = .current
    ) -> DueLabel {
        let targetStart = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: todayStart, to: targetStart).day ?? 0
        let overdue = isAllDay ? (targetStart < todayStart) : (date < now)
        if days == 0 {
            return DueLabel(text: isAllDay ? "今天" : "今天 \(shortTime(date, timeZone: timeZone))", overdue: overdue)
        }
        if days == 1 {
            return DueLabel(text: isAllDay ? "明天" : "明天 \(shortTime(date, timeZone: timeZone))", overdue: false)
        }
        if days == -1 {
            return DueLabel(text: isAllDay ? "昨天" : "昨天 \(shortTime(date, timeZone: timeZone))", overdue: true)
        }
        return DueLabel(text: isAllDay ? shortDate(date, timeZone: timeZone) : shortDateTime(date, timeZone: timeZone), overdue: overdue)
    }

    static func relativeDueLabel(
        dueAt: String?,
        isAllDay: Bool,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> (text: String, overdue: Bool)? {
        guard let date = parseISO(dueAt) else { return nil }
        let cal = gregorianCalendar(in: timeZone)
        let todayStart = cal.startOfDay(for: now)
        let label = relativeDueLabel(
            date: date,
            isAllDay: isAllDay,
            now: now,
            calendar: cal,
            todayStart: todayStart,
            timeZone: timeZone
        )
        return (label.text, label.overdue)
    }

    /// Returns the next upcoming Monday (always 1..7 days ahead of `reference`) at local start-of-day.
    static func nextMonday(from reference: Date = Date(), timeZone: TimeZone = .current) -> Date {
        let cal = gregorianCalendar(in: timeZone)
        let start = cal.startOfDay(for: reference)
        // Gregorian weekday: 1 = Sun, 2 = Mon, ..., 7 = Sat
        let weekday = cal.component(.weekday, from: start)
        let daysUntilMonday = (9 - weekday) % 7
        let offset = (daysUntilMonday == 0) ? 7 : daysUntilMonday
        return cal.date(byAdding: .day, value: offset, to: start) ?? start.addingTimeInterval(Double(offset) * 86_400)
    }
}

enum VitalError: LocalizedError, Equatable {
    case invalidURL
    case unauthorized
    case conflict(message: String)
    case server(status: Int, code: String?, message: String)
    case network(String)
    case decoding(String)
    case keychain(OSStatus)
    case cancelled
    case calendarDenied

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "服务地址无效，请检查后重试。"
        case .unauthorized:
            return "登录状态已过期，请重新登录。"
        case .conflict(let msg):
            return msg.isEmpty ? "内容已在其他设备更新，请选择保留或刷新。" : msg
        case .server(_, _, let message):
            return message
        case .network(let msg):
            return "网络请求失败：\(msg)"
        case .decoding(let msg):
            return "响应解析失败：\(msg)"
        case .keychain(let status):
            if let detail = SecCopyErrorMessageString(status, nil) as String?, !detail.isEmpty {
                return "系统钥匙串操作失败（\(status)：\(detail)）。"
            }
            return "系统钥匙串操作失败（\(status)）。"
        case .cancelled:
            return "已取消操作。"
        case .calendarDenied:
            return "未获得系统日历读取权限，请前往系统设置开启。"
        }
    }
}
