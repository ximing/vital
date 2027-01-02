import Foundation
import Observation

/// Independently-observable reports, review sidebar, draft persistence, and detached flush store.
@MainActor
@Observable
final class ReportsStore {
    @ObservationIgnored private let context: SessionContext

    var reportPeriodType: ReportPeriodType = .daily
    var reportAnchorDate: Date = Date()
    var reportList: [ReportListItem] = [] {
        didSet {
            if oldValue != reportList {
                reportListRevision &+= 1
            }
        }
    }
    @ObservationIgnored private(set) var reportListRevision: Int = 0
    var reportsNextCursor: String? = nil
    var loadingMoreReports: Bool = false
    var selectedReport: VitalReport? = nil
    var selectedReportReview: ReportReview? = nil
    var reportReviewError: String? = nil
    var reportOverview: ReportOverview? = nil
    var reportDrafts: [String: ReportDraft] = [:]
    var reportConflictByReportId: [String: String] = [:]
    var reportLastFlushedSavedAt: [String: Date] = [:]
    var loadingReports: Bool = false

    @ObservationIgnored private var reportGeneration: Int = 0
    @ObservationIgnored private var loadingMoreReportsGen: Int? = nil
    @ObservationIgnored private var inFlightDetachedFlushes: [String: Task<Void, Never>] = [:]

    init(context: SessionContext) {
        self.context = context
    }

    // MARK: - Conflict & Draft Queries

    var hasUnsavedDrafts: Bool {
        !reportDrafts.isEmpty
    }

    var hasFlushableUnsavedDrafts: Bool {
        reportDrafts.keys.contains { reportConflictByReportId[$0] == nil }
    }

    func reportConflict(for reportId: String) -> String? {
        reportConflictByReportId[reportId]
    }

    func setReportConflict(_ message: String?, for reportId: String) {
        if let message, !message.isEmpty {
            reportConflictByReportId[reportId] = message
        } else {
            reportConflictByReportId.removeValue(forKey: reportId)
        }
    }

    /// Compatibility accessor scoped to `selectedReport?.id`.
    var reportConflictMessage: String? {
        get { selectedReport.flatMap { reportConflictByReportId[$0.id] } }
        set {
            if let currentId = selectedReport?.id {
                setReportConflict(newValue, for: currentId)
            } else if newValue == nil {
                if !reportConflictByReportId.isEmpty {
                    reportConflictByReportId = [:]
                }
            }
        }
    }

    func loadDrafts(for session: StoredSession) {
        reportDrafts = context.accountStore.loadReportDrafts(origin: session.origin, userId: session.user.id)
    }

    // MARK: - Period Navigation

    /// Whether `reportAnchorDate` falls inside the user's current period (in `userTimeZone`),
    /// so we omit `at` (letting the server compute today cleanly even when local TZ is ahead of `user.timezone`)
    /// and accurately disable the forward `>` button.
    var isViewingCurrentReportPeriod: Bool {
        let _ = context.currentDayKey
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = context.userTimeZone
        let now = Date()
        switch reportPeriodType {
        case .daily:
            return VitalDate.ymd(reportAnchorDate, timeZone: context.userTimeZone) >= VitalDate.ymd(now, timeZone: context.userTimeZone)
        case .weekly:
            let weekStart = context.weekStartsOnMonday ? 1 : 0
            return VitalDate.startOfWeekYMD(for: reportAnchorDate, weekStartsOn: weekStart, timeZone: context.userTimeZone)
                >= VitalDate.startOfWeekYMD(for: now, weekStartsOn: weekStart, timeZone: context.userTimeZone)
        case .monthly:
            return cal.isDate(reportAnchorDate, equalTo: now, toGranularity: .month)
                || reportAnchorDate > now
        case .yearly:
            return cal.isDate(reportAnchorDate, equalTo: now, toGranularity: .year)
                || reportAnchorDate > now
        }
    }

    var canShiftReportForward: Bool {
        !isViewingCurrentReportPeriod
    }

    func upsertReportListItem(from report: VitalReport) {
        let summary = ReportListItem(
            id: report.id,
            type: report.type,
            periodStart: report.periodStart,
            periodEnd: report.periodEnd,
            title: report.title,
            revision: report.revision,
            snapshotAt: report.snapshotAt,
            createdAt: report.createdAt,
            updatedAt: report.updatedAt
        )
        if let idx = reportList.firstIndex(where: { $0.id == report.id }) {
            reportList[idx] = summary
        } else {
            reportList.insert(summary, at: 0)
            reportList.sort { $0.periodStart > $1.periodStart }
        }
    }

    func refreshReportListOnly() async {
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
        let rGen = reportGeneration
        let periodType = reportPeriodType
        if let col = try? await api.listReports(type: periodType, limit: 50),
           context.isCurrentSession(sGen), reportGeneration == rGen, reportPeriodType == periodType {
            reportList = col.items
            reportsNextCursor = col.nextCursor
            if let current = selectedReport, current.type == periodType {
                upsertReportListItem(from: current)
            }
        }
    }

    func refreshReports() async {
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
        reportGeneration += 1
        let rGen = reportGeneration
        loadingReports = true
        defer {
            if reportGeneration == rGen { loadingReports = false }
        }
        // Omit `at` for current period so a local timezone ahead of `user.timezone` never triggers 400.
        let anchorYmd: String? = isViewingCurrentReportPeriod
            ? nil
            : VitalDate.ymd(reportAnchorDate, timeZone: context.userTimeZone)
        do {
            async let listTask = api.listReports(type: reportPeriodType, limit: 50)
            async let currentTask = api.getCurrentReport(type: reportPeriodType, at: anchorYmd)
            async let overviewTask = api.getReportOverview(type: reportPeriodType, at: anchorYmd)
            let (col, current, overview) = try await (listTask, currentTask, overviewTask)
            guard context.isCurrentSession(sGen), reportGeneration == rGen else { return }
            reportList = col.items
            reportsNextCursor = col.nextCursor
            // `getCurrentReport` lazily inserts a brand-new period row; ensure it appears in the left list even if `listReports` raced ahead.
            upsertReportListItem(from: current)
            if selectedReportReview != nil && selectedReportReview?.reportId != current.id {
                selectedReportReview = nil
            }
            selectedReport = current
            reportOverview = overview
            if latestReportDraft(reportId: current.id) == nil {
                setReportConflict(nil, for: current.id)
            }
            await loadReportReview(reportId: current.id)
        } catch {
            if context.isCurrentSession(sGen) && reportGeneration == rGen {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func loadMoreReports() async {
        guard let api = context.api, let cursor = reportsNextCursor else { return }
        let sGen = context.sessionGeneration
        guard !(loadingMoreReports && loadingMoreReportsGen == sGen) else { return }
        let rGen = reportGeneration
        loadingMoreReports = true
        loadingMoreReportsGen = sGen
        defer {
            if loadingMoreReportsGen == sGen {
                loadingMoreReports = false
                loadingMoreReportsGen = nil
            }
        }
        do {
            let col = try await api.listReports(type: reportPeriodType, cursor: cursor, limit: 50)
            guard context.isCurrentSession(sGen), reportGeneration == rGen else { return }
            let existing = Set(reportList.map(\.id))
            reportList.append(contentsOf: col.items.filter { !existing.contains($0.id) })
            reportsNextCursor = col.nextCursor
        } catch {
            if context.isCurrentSession(sGen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func shiftReportPeriod(_ delta: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = context.userTimeZone
        let today = Date()
        if delta > 0 && !canShiftReportForward { return }
        let candidate: Date?
        switch reportPeriodType {
        case .daily:
            candidate = cal.date(byAdding: .day, value: delta, to: reportAnchorDate)
        case .weekly:
            candidate = cal.date(byAdding: .day, value: delta * 7, to: reportAnchorDate)
        case .monthly:
            candidate = cal.date(byAdding: .month, value: delta, to: reportAnchorDate)
        case .yearly:
            candidate = cal.date(byAdding: .year, value: delta, to: reportAnchorDate)
        }
        guard let candidate else { return }
        reportAnchorDate = min(candidate, today)
        Task { await refreshReports() }
    }

    @discardableResult
    func openReport(id: String) async -> VitalReport? {
        guard let api = context.api else { return nil }
        let sGen = context.sessionGeneration
        reportGeneration += 1
        let rGen = reportGeneration
        if selectedReportReview != nil && selectedReportReview?.reportId != id {
            selectedReportReview = nil
        }
        if reportReviewError != nil {
            reportReviewError = nil
        }
        loadingReports = true
        defer {
            if reportGeneration == rGen { loadingReports = false }
        }
        do {
            let rep = try await api.getReport(id: id)
            guard !Task.isCancelled, context.isCurrentSession(sGen), reportGeneration == rGen else { return nil }
            let typeChanged = (reportPeriodType != rep.type)
            reportPeriodType = rep.type
            if selectedReportReview != nil && selectedReportReview?.reportId != rep.id {
                selectedReportReview = nil
            }
            selectedReport = rep
            if latestReportDraft(reportId: rep.id) == nil {
                setReportConflict(nil, for: rep.id)
            }
            if let anchor = VitalDate.parseYMD(rep.periodStart, timeZone: context.userTimeZone) {
                reportAnchorDate = min(anchor, Date())
                let ovAt = isViewingCurrentReportPeriod ? nil : rep.periodStart
                if let ov = try? await api.getReportOverview(type: rep.type, at: ovAt),
                   context.isCurrentSession(sGen), reportGeneration == rGen {
                    reportOverview = ov
                }
            }
            guard !Task.isCancelled, context.isCurrentSession(sGen), reportGeneration == rGen else { return nil }
            if typeChanged || reportList.isEmpty {
                if let col = try? await api.listReports(type: rep.type, limit: 50),
                   context.isCurrentSession(sGen), reportGeneration == rGen {
                    reportList = col.items
                    reportsNextCursor = col.nextCursor
                }
            }
            guard !Task.isCancelled, context.isCurrentSession(sGen), reportGeneration == rGen else { return nil }
            await loadReportReview(reportId: rep.id)
            guard !Task.isCancelled, context.isCurrentSession(sGen), reportGeneration == rGen else { return nil }
            return rep
        } catch {
            if context.isCurrentSession(sGen) && reportGeneration == rGen {
                context.showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    func loadReportReview(reportId: String) async {
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
        if reportReviewError != nil {
            reportReviewError = nil
        }
        do {
            let review = try await api.getReportReview(id: reportId)
            guard context.isCurrentSession(sGen), selectedReport?.id == reportId else { return }
            selectedReportReview = review
            if reportReviewError != nil {
                reportReviewError = nil
            }
        } catch VitalError.cancelled {
            return
        } catch is CancellationError {
            return
        } catch {
            if context.isCurrentSession(sGen) && selectedReport?.id == reportId {
                reportReviewError = error.localizedDescription
            }
        }
    }

    // MARK: - Save, Fill & AI Generation

    func saveReport(
        _ report: VitalReport,
        title: String,
        bodyMd: String,
        baseRevision: Int? = nil,
        silentToast: Bool = false,
        showErrorToast: Bool? = nil,
        clearDraft: Bool = true
    ) async -> VitalReport? {
        guard let api = context.api else { return nil }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            if showErrorToast ?? !silentToast { context.showToast("复盘标题不能为空", isError: true) }
            return nil
        }
        let gen = context.sessionGeneration
        do {
            let saved = try await api.patchReport(
                id: report.id,
                revision: baseRevision ?? report.revision,
                title: cleanTitle,
                bodyMd: bodyMd
            )
            guard context.isCurrentSession(gen) else { return nil }
            context.markLocalMutation()
            setReportConflict(nil, for: report.id)
            if selectedReport?.id == saved.id {
                selectedReport = saved
            }
            if let idx = reportList.firstIndex(where: { $0.id == saved.id }) {
                reportList[idx].title = saved.title
                reportList[idx].revision = saved.revision
                reportList[idx].updatedAt = saved.updatedAt
            }
            if clearDraft {
                clearReportDraft(reportId: report.id)
            }
            if !silentToast {
                context.showToast("复盘已保存（v\(saved.revision)）")
            }
            return saved
        } catch VitalError.conflict(let msg) {
            if context.isCurrentSession(gen) {
                setReportConflict(msg, for: report.id)
                context.showToast("复盘已在其他设备修改，可复制本机内容或刷新合并", isError: true)
                context.notifyDraftsClearedIfWindowHidden()
            }
            return nil
        } catch {
            if context.isCurrentSession(gen) && (showErrorToast ?? (!silentToast || context.isValidationError(error))) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    @discardableResult
    func fillCurrentReport(
        _ report: VitalReport,
        dirtyTitle: String? = nil,
        dirtyBody: String? = nil,
        baseRevision: Int? = nil
    ) async -> (report: VitalReport?, didFill: Bool) {
        guard let api = context.api else { return (nil, false) }
        let gen = context.sessionGeneration
        var target = report
        var savedPreEdit: VitalReport? = nil
        // Save local edits first so `fillReport` appends cleanly instead of discarding unsaved changes.
        if let dirtyTitle, let dirtyBody {
            guard let saved = await saveReport(
                report,
                title: dirtyTitle,
                bodyMd: dirtyBody,
                baseRevision: baseRevision,
                silentToast: true,
                showErrorToast: true
            ) else {
                return (nil, false)
            }
            target = saved
            savedPreEdit = saved
        }
        do {
            let updated = try await api.fillReport(id: target.id, revision: target.revision)
            guard context.isCurrentSession(gen) else { return (savedPreEdit, false) }
            context.markLocalMutation()
            selectedReport = updated
            upsertReportListItem(from: updated)
            clearReportDraft(reportId: updated.id)
            context.showToast("已填充本期任务与收集汇总")
            return (updated, true)
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return (savedPreEdit, false)
        }
    }

    @discardableResult
    func generateCurrentReportAI(
        _ report: VitalReport,
        dirtyTitle: String? = nil,
        dirtyBody: String? = nil,
        baseRevision: Int? = nil
    ) async -> VitalReport? {
        guard let api = context.api else { return nil }
        guard report.type == .daily else {
            context.showToast("服务端目前仅支持日复盘 AI 生成", isError: true)
            return nil
        }
        let gen = context.sessionGeneration
        var target = report
        // Flush unsaved local edits first so async worker generation never collides with dirty client state.
        if let dirtyTitle, let dirtyBody {
            guard let saved = await saveReport(
                report,
                title: dirtyTitle,
                bodyMd: dirtyBody,
                baseRevision: baseRevision,
                silentToast: true,
                showErrorToast: true
            ) else {
                return nil
            }
            target = saved
        }
        do {
            let result = try await api.generateReport(id: target.id)
            guard context.isCurrentSession(gen) else { return nil }
            if result.status == "queued" {
                context.showToast("已加入 AI 复盘生成队列，稍后自动同步")
                return target
            } else {
                context.showToast("当前服务端未开启 AI 复盘生成", isError: true)
                return target
            }
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return target
        }
    }

    // MARK: - Local Drafts & Detached Background Flush

    func latestReportDraft(reportId: String) -> ReportDraft? {
        guard let session = context.session else { return reportDrafts[reportId] }
        return context.accountStore.loadReportDrafts(origin: session.origin, userId: session.user.id)[reportId] ?? reportDrafts[reportId]
    }

    func saveReportDraft(
        reportId: String,
        title: String,
        bodyMd: String,
        baseRevision: Int,
        immediate: Bool = false,
        savedAt: Date = Date()
    ) {
        guard let session = context.session else { return }
        let draft = ReportDraft(reportId: reportId, title: title, bodyMd: bodyMd, baseRevision: baseRevision, savedAt: savedAt)
        context.accountStore.saveReportDraft(draft, origin: session.origin, userId: session.user.id, immediate: immediate)
        // Only publish clean -> dirty transition to avoid tree-wide SwiftUI invalidation on every keystroke,
        // unless saving an immediate snapshot (e.g., on disappear / detached flush).
        if reportDrafts[reportId] == nil || immediate {
            reportDrafts[reportId] = draft
        }
    }

    func flushDetachedReportEdit(
        reportId: String,
        periodType: String,
        periodKey: String,
        content: String,
        baseUpdatedAt: String? = nil,
        title: String? = nil,
        baseRevision: Int? = nil,
        draftSavedAt: Date? = nil
    ) {
        let previous = inFlightDetachedFlushes[reportId]

        let existingDraft = latestReportDraft(reportId: reportId)
        let cachedSelected = (selectedReport?.id == reportId) ? selectedReport : nil
        let cachedListItem = reportList.first(where: { $0.id == reportId })

        let effectiveTitle: String = {
            if let raw = title?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            if let raw = existingDraft?.title.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            if let raw = cachedSelected?.title.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            if let raw = cachedListItem?.title.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            let fallbackKey = periodKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !fallbackKey.isEmpty { return fallbackKey }
            return ReportPeriodType(rawValue: periodType)?.label ?? "复盘"
        }()

        let effectiveBaseRevision: Int = {
            if let rev = baseRevision { return rev }
            if let rev = existingDraft?.baseRevision { return rev }
            if let raw = baseUpdatedAt?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsedRev = Int(raw) {
                return parsedRev
            }
            if let rev = cachedSelected?.revision { return rev }
            if let rev = cachedListItem?.revision { return rev }
            return 0
        }()

        let effectiveSavedAt: Date = {
            if let draftSavedAt { return draftSavedAt }
            if let existingDraft,
               existingDraft.bodyMd == content,
               existingDraft.title == effectiveTitle {
                return existingDraft.savedAt
            }
            let now = Date()
            if let existing = existingDraft?.savedAt, now <= existing {
                return existing.addingTimeInterval(0.000_001)
            }
            return now
        }()

        saveReportDraft(
            reportId: reportId,
            title: effectiveTitle,
            bodyMd: content,
            baseRevision: effectiveBaseRevision,
            immediate: true,
            savedAt: effectiveSavedAt
        )

        guard context.api != nil, context.online, context.isAuthenticated else { return }
        let gen = context.sessionGeneration
        let baselineReport = cachedSelected ?? VitalReport(
            id: reportId,
            type: cachedListItem?.type ?? ReportPeriodType(rawValue: periodType) ?? reportPeriodType,
            periodStart: cachedListItem?.periodStart ?? periodKey,
            periodEnd: cachedListItem?.periodEnd ?? periodKey,
            title: effectiveTitle,
            revision: effectiveBaseRevision,
            snapshotAt: cachedListItem?.snapshotAt,
            createdAt: cachedListItem?.createdAt ?? "",
            updatedAt: cachedListItem?.updatedAt ?? baseUpdatedAt ?? "",
            bodyMd: content,
            embeds: nil
        )

        let work = Task<Void, Never> { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.context.isCurrentSession(gen) else { return }
            guard let latestDraft = self.latestReportDraft(reportId: reportId) else { return }
            // Skip if superseded by a newer edit/flush snapshot or already in conflict.
            if latestDraft.savedAt > effectiveSavedAt { return }
            guard self.reportConflict(for: reportId) == nil else { return }

            let sendRevision = latestDraft.baseRevision
            var targetReport = (self.selectedReport?.id == reportId ? self.selectedReport : nil) ?? baselineReport
            targetReport.revision = sendRevision

            let saved = await self.saveReport(
                targetReport,
                title: effectiveTitle,
                bodyMd: content,
                baseRevision: sendRevision,
                silentToast: true,
                clearDraft: false
            )
            guard self.context.isCurrentSession(gen) else { return }
            if let saved {
                if let prevFlushed = self.reportLastFlushedSavedAt[reportId] {
                    if effectiveSavedAt > prevFlushed {
                        self.reportLastFlushedSavedAt[reportId] = effectiveSavedAt
                    }
                } else {
                    self.reportLastFlushedSavedAt[reportId] = effectiveSavedAt
                }
                if let currentDraft = self.latestReportDraft(reportId: reportId) {
                    if currentDraft.savedAt <= effectiveSavedAt {
                        self.clearReportDraft(reportId: reportId)
                    } else if currentDraft.baseRevision == sendRevision {
                        self.saveReportDraft(
                            reportId: reportId,
                            title: currentDraft.title,
                            bodyMd: currentDraft.bodyMd,
                            baseRevision: saved.revision,
                            immediate: true,
                            savedAt: currentDraft.savedAt
                        )
                    }
                } else {
                    self.clearReportDraft(reportId: reportId)
                }
            }
        }
        inFlightDetachedFlushes[reportId] = work
        Task { @MainActor [weak self] in
            await work.value
            if self?.inFlightDetachedFlushes[reportId] == work {
                self?.inFlightDetachedFlushes.removeValue(forKey: reportId)
            }
        }
    }

    func clearReportDraft(reportId: String) {
        if reportDrafts[reportId] != nil {
            reportDrafts.removeValue(forKey: reportId)
        }
        if let session = context.session {
            context.accountStore.removeReportDraft(reportId: reportId, origin: session.origin, userId: session.user.id)
        }
        context.notifyDraftsClearedIfWindowHidden()
    }

    // MARK: - Lifecycle Cleanup

    func trimMemory(hasAnyUnsavedWork: Bool) {
        guard !hasAnyUnsavedWork else { return }
        reportList = []
        reportsNextCursor = nil
        selectedReport = nil
        selectedReportReview = nil
        if reportReviewError != nil { reportReviewError = nil }
        reportOverview = nil
        if !reportLastFlushedSavedAt.isEmpty { reportLastFlushedSavedAt.removeAll() }
    }

    func clearForSignOut() {
        reportGeneration += 1
        for work in inFlightDetachedFlushes.values { work.cancel() }
        inFlightDetachedFlushes.removeAll()
        loadingMoreReportsGen = nil
        if loadingMoreReports { loadingMoreReports = false }
        if !reportConflictByReportId.isEmpty { reportConflictByReportId = [:] }
        if !reportLastFlushedSavedAt.isEmpty { reportLastFlushedSavedAt = [:] }
        loadingReports = false
        reportList = []
        reportsNextCursor = nil
        selectedReport = nil
        selectedReportReview = nil
        if reportReviewError != nil { reportReviewError = nil }
        reportOverview = nil
        reportDrafts = [:]
    }
}
