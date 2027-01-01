import AppKit
import SwiftUI
import XCTest
@testable import VitalMac

private final class OfflineStubProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

@MainActor
final class WindowTests: XCTestCase {
    private func demoStore(authenticated: Bool = true) -> VitalStore {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [OfflineStubProtocol.self]
        let session = URLSession(configuration: cfg)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-preview-\(UUID().uuidString)", isDirectory: true)
        let store = VitalStore(transport: session, baseStorageDirectory: tempDir, persistPreferences: false)
        guard authenticated else { return store }

        let nowISO = VitalDate.formatISOUTC(Date())
        let user = UserProfile(id: "u-demo", email: "demo@vital.plus", displayName: "示例用户")
        store.activateSession(
            StoredSession(origin: "https://vital.aimo.plus", accessToken: "demo-token", refreshToken: "demo-rt", user: user),
            persistToKeychain: false
        )

        let listInbox = VitalList(id: "list-inbox", kind: "inbox", name: "默认清单", color: nil, icon: nil, parentId: nil, sortOrder: 0, pinned: false, isArchived: false)
        let listWork = VitalList(id: "list-work", kind: "user", name: "产品与工程", color: nil, icon: nil, parentId: nil, sortOrder: 1, pinned: true, isArchived: false)
        store.lists = [listInbox, listWork]
        store.tags = [VitalTag(id: "tag-1", name: "macOS", color: nil), VitalTag(id: "tag-2", name: "高优", color: nil)]

        let t1 = VitalTask(
            id: "t-1", listId: "list-work", parentId: nil, outcomeId: "out-1",
            title: "完成 Vital macOS 原生 Swift 首期验收",
            notes: "## 检查项\n- 统一账号 PKCE 登录\n- EventKit 系统日历同步\n- 置顶悬浮强提醒卡片",
            status: .doing, priority: 0, pinned: true, estimateMinutes: 45, deferCount: 0, delegable: true,
            habitId: nil, habitSeq: nil, calendarKey: nil, agentScheduled: false, isMilestone: true,
            dueAt: nowISO, startAt: nowISO, reminderMode: "offset", reminderOffsetMinutes: 15, reminderAt: nowISO,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: "weekdays", recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: ["tag-1", "tag-2"], deletedAt: nil,
            createdAt: nowISO, updatedAt: nowISO
        )
        let t2 = VitalTask(
            id: "t-2", listId: "list-inbox", parentId: nil, outcomeId: "out-2",
            title: "复核年底桌面端发布说明",
            notes: "保留 Tauri 三端包，同时挂载 Vital-Native DMG。",
            status: .todo, priority: 3, pinned: false, estimateMinutes: 20, deferCount: 0, delegable: false,
            habitId: nil, habitSeq: nil, calendarKey: "mac:cal-demo-1", agentScheduled: false, isMilestone: false,
            dueAt: nowISO, startAt: nil, reminderMode: nil, reminderOffsetMinutes: nil, reminderAt: nil,
            isAllDay: true, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 1, tagIds: [], deletedAt: nil,
            createdAt: nowISO, updatedAt: nowISO
        )
        store.tasks = [t1, t2]
        store.selectedTaskId = t1.id
        store.taskCounts = [SmartListId.today.rawValue: 2, "list-work": 1, "list-inbox": 1]

        let out1 = VitalOutcome(
            id: "out-1", name: "Vital macOS 原生客户端", status: "open", createdBy: "user",
            ruleSignal: "up", ruleNextStep: "完成本机打包与暗色视觉验收",
            agentHeadline: "首期六大模块与原生系统集成均已就绪", agentSuggestion: nil, agentState: "idle",
            agentUpdatedAt: nowISO, lastActivityAt: nowISO, sortOrder: 0,
            openTaskCount: 4, completedLast7d: 6, materialCount: 3, milestoneDone: 2, milestoneTotal: 3
        )
        let out2 = VitalOutcome(
            id: "out-2", name: "跨端发布流水线统一", status: "open", createdBy: "user",
            ruleSignal: "flat", ruleNextStep: "验证 GitHub Release 同时产出 Tauri 与 Native 安装包",
            agentHeadline: nil, agentSuggestion: nil, agentState: "idle",
            agentUpdatedAt: nowISO, lastActivityAt: nowISO, sortOrder: 1,
            openTaskCount: 2, completedLast7d: 3, materialCount: 5, milestoneDone: 1, milestoneTotal: 2
        )
        store.outcomes = [out1, out2]
        store.todayDashboard = TodayDashboard(
            outcomes: [out1, out2],
            tasks: [t1, t2],
            nextCursor: nil,
            taskTotal: 2,
            doneTodayCount: 1,
            pulse: TodayPulse(inboxPending: 4, reportStreak: 12, todayReportId: "rep-1", upcomingDay: UpcomingDaySummary(id: "d1", title: "元旦", name: "元旦", date: "2027-01-01", daysUntil: 1)),
            now: TodayNow(
                continuousMinutes: 90,
                quiet: false,
                recommendations: [NowRecommendation(taskId: t1.id, title: t1.title, estimateMinutes: 45, outcomeId: out1.id, dueAt: nowISO, dueSoon: true)],
                reason: "接下来有 90 分钟连续空闲，适合推进高优任务。"
            ),
            generatedAt: nowISO
        )

        store.calendarInstances = [
            CalendarInstance(
                taskId: t1.id, listId: t1.listId, title: t1.title,
                occurrenceAt: VitalDate.formatISO(Date()),
                endsAt: VitalDate.formatISO(Date().addingTimeInterval(5400)),
                habitId: nil, calendarKey: nil, isAllDay: false, status: .doing, priority: 3, pinned: true
            ),
            CalendarInstance(
                taskId: "t-overlap", listId: t1.listId, title: "并行评审会议（重叠分列）",
                occurrenceAt: VitalDate.formatISO(Date().addingTimeInterval(1800)),
                endsAt: VitalDate.formatISO(Date().addingTimeInterval(5400)),
                habitId: nil, calendarKey: "mac:cal-overlap-1", isAllDay: false, status: .todo, priority: 2, pinned: false
            ),
            CalendarInstance(
                taskId: t2.id, listId: t2.listId, title: "团队同步例会（系统日历）",
                occurrenceAt: VitalDate.formatISO(Date().addingTimeInterval(7200)),
                endsAt: VitalDate.formatISO(Date().addingTimeInterval(10800)),
                habitId: nil, calendarKey: "mac:cal-demo-1", isAllDay: false, status: .todo, priority: 1, pinned: false
            ),
        ]

        store.todayCalendarInstances = store.calendarInstances

        let inb1 = InboxItem(
            id: "inb-1", title: "Mineral Garden 桌面视觉规范笔记", outcomeId: out1.id,
            originalUrl: "https://vital.aimo.plus", canonicalUrl: nil,
            extractedText: "以内容为主，对齐与留白先于分隔线。", excerpt: "原生 macOS 客户端视觉与低内存常驻设计要点。",
            byline: "Vital Team", siteName: "vital.aimo.plus", status: "unread", source: "manual",
            capturedAt: nowISO, readAt: nil, convertedTaskId: nil, tagIds: ["tag-1"], assets: nil,
            deletedAt: nil, createdAt: nowISO, updatedAt: nowISO
        )
        store.inboxItems = [inb1]
        store.selectedInboxId = inb1.id
        store.selectedInboxDetail = inb1
        store.loadedInboxBodyId = inb1.id
        store.selectedInboxMarkdown = "# Mineral Garden 原生排版\n\n- 保持柔和浅绿画布与高对比度正文\n- 关闭主窗口后仅保留菜单栏和桌面小组件常驻\n\n> 对齐和留白先于分隔线。"

        store.habits = [
            VitalHabit(id: "h-1", name: "晨间喝水 8 杯", kind: "count", targetCount: 8, windowStart: "07:00", windowEnd: "22:00", active: true, createdBy: "user", sortOrder: 0, outcomeId: nil, todayDone: 5, todayTotal: 8),
            VitalHabit(id: "h-2", name: "睡前阅读 30 分钟", kind: "daily", targetCount: nil, windowStart: nil, windowEnd: nil, active: true, createdBy: "user", sortOrder: 1, outcomeId: nil, todayDone: 1, todayTotal: 1),
        ]

        let repItem = ReportListItem(id: "rep-1", type: .daily, periodStart: "2026-12-31", periodEnd: "2027-01-01", title: "2026-12-31 日复盘", revision: 2, snapshotAt: nil, createdAt: nowISO, updatedAt: nowISO)
        store.reportList = [repItem]
        store.selectedReport = VitalReport(
            id: "rep-1", type: .daily, periodStart: "2026-12-31", periodEnd: "2027-01-01",
            title: "2026-12-31 日复盘", revision: 2, snapshotAt: nil, createdAt: nowISO, updatedAt: nowISO,
            bodyMd: "## 今日推进\n- 完成 Vital macOS 原生 Swift 客户端一期工程\n- 保留 Tauri 三端构建并新增独立原生 DMG 打包",
            embeds: nil
        )
        store.selectedReportReview = ReportReview(
            reportId: "rep-1", type: .daily, periodStart: "2026-12-31", periodEnd: "2026-12-31",
            completed: [ReportReviewTask(taskId: t1.id, title: t1.title, priority: 3, status: .done, dueAt: nowISO, completedAt: nowISO, completionId: "c1", listId: t1.listId)],
            carried: [ReportCarriedTask(taskId: t2.id, title: t2.title, priority: 1, dueAt: nowISO, listId: t2.listId, status: .todo, completedAt: nil, completionId: nil, deleted: false)],
            captured: [ReportReviewInbox(inboxId: inb1.id, title: inb1.title, status: "unread", capturedAt: nowISO)],
            habitProgress: [ReviewHabitProgress(habitId: "h-1", title: "晨间喝水 8 杯", done: 5, target: 8)]
        )
        store.availableCalendars = [
            CalendarSourceInfo(id: "cal-work", title: "工作日程", sourceTitle: "iCloud", isSubscribed: false),
            CalendarSourceInfo(id: "cal-holiday", title: "中国大陆节假日", sourceTitle: "已订阅", isSubscribed: true),
        ]
        store.syncWidgetAndBadge()
        return store
    }

    func testViewsInstantiateAndOptionallyRenderPreviews() throws {
        let outDir = ProcessInfo.processInfo.environment["VITAL_PREVIEWS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        }

        let authStore = demoStore(authenticated: false)
        let todayStore = demoStore(authenticated: true)
        let todayDrawerStore = demoStore(authenticated: true)
        if let firstToday = todayDrawerStore.todayDashboard?.tasks.first {
            todayDrawerStore.openTodayInspector(task: firstToday)
        }
        let todosStore = demoStore(authenticated: true); todosStore.activeSection = .todos
        let scheduleStore = demoStore(authenticated: true); scheduleStore.activeSection = .schedule
        let scheduleDrawerStore = demoStore(authenticated: true)
        scheduleDrawerStore.activeSection = .schedule
        if let firstToday = scheduleDrawerStore.todayDashboard?.tasks.first {
            scheduleDrawerStore.openTaskInspector(task: firstToday, in: .schedule)
        }
        let inboxStore = demoStore(authenticated: true); inboxStore.activeSection = .inbox
        let habitsStore = demoStore(authenticated: true); habitsStore.activeSection = .habits
        let reportsStore = demoStore(authenticated: true); reportsStore.activeSection = .reports
        let reportsDrawerStore = demoStore(authenticated: true)
        reportsDrawerStore.activeSection = .reports
        if let firstToday = reportsDrawerStore.todayDashboard?.tasks.first {
            reportsDrawerStore.openTaskInspector(task: firstToday, in: .reports)
        }

        let alertState = StickyAlertState()
        alertState.push(StickyAlertItem(id: "a1", title: "提交架构评审", body: "距离会议开始还有 15 分钟", url: "/todos/lists/list-work?task=t-1"))

        // Always verify SwiftUI view construction (works on headless CI)
        _ = RootView(store: authStore)
        _ = RootView(store: todayStore)
        _ = RootView(store: todosStore)
        _ = RootView(store: scheduleStore)
        _ = RootView(store: scheduleDrawerStore)
        _ = RootView(store: inboxStore)
        _ = RootView(store: habitsStore)
        _ = RootView(store: reportsStore)
        _ = RootView(store: reportsDrawerStore)
        _ = SettingsView(store: todayStore)
        _ = DesktopWidgetBodyView(store: todayStore)
        _ = StickyAlertBodyView(state: alertState, onOpen: { _ in }, onSnooze: { _ in }, onDismiss: { _ in }, onDismissAll: {})

        let hasWindowServer = (CGSessionCopyCurrentDictionary() != nil)
        let isHeadlessCI = (ProcessInfo.processInfo.environment["CI"] != nil && outDir == nil)
        guard hasWindowServer && !isHeadlessCI else { return }

        _ = NSApplication.shared
        try render(RootView(store: authStore), size: CGSize(width: 1160, height: 740), dark: false, to: outDir?.appendingPathComponent("auth-light.png"))
        try render(RootView(store: authStore), size: CGSize(width: 1160, height: 740), dark: true, to: outDir?.appendingPathComponent("auth-dark.png"))
        try render(RootView(store: authStore), size: CGSize(width: 940, height: 620), dark: true, to: outDir?.appendingPathComponent("auth-dark-940.png"))
        try render(RootView(store: todayStore), size: CGSize(width: 1200, height: 780), dark: false, to: outDir?.appendingPathComponent("today-light.png"))
        try render(RootView(store: todayStore), size: CGSize(width: 1200, height: 780), dark: true, to: outDir?.appendingPathComponent("today-dark.png"))
        try render(RootView(store: todayDrawerStore), size: CGSize(width: 1200, height: 780), dark: false, to: outDir?.appendingPathComponent("today-drawer-light.png"))
        try render(RootView(store: todayDrawerStore), size: CGSize(width: 1200, height: 780), dark: true, to: outDir?.appendingPathComponent("today-drawer-dark.png"))
        try render(RootView(store: todayDrawerStore), size: CGSize(width: 1360, height: 780), dark: true, to: outDir?.appendingPathComponent("today-drawer-docked-dark.png"))
        try render(RootView(store: todayDrawerStore), size: CGSize(width: 940, height: 680), dark: true, to: outDir?.appendingPathComponent("today-drawer-dark-940.png"))
        try render(RootView(store: todosStore), size: CGSize(width: 1240, height: 780), dark: false, to: outDir?.appendingPathComponent("todos-light.png"))
        try render(RootView(store: todosStore), size: CGSize(width: 1240, height: 780), dark: true, to: outDir?.appendingPathComponent("todos-dark.png"))
        try render(RootView(store: todosStore), size: CGSize(width: 940, height: 680), dark: true, to: outDir?.appendingPathComponent("todos-dark-940.png"))
        try render(RootView(store: scheduleStore), size: CGSize(width: 1200, height: 780), dark: true, to: outDir?.appendingPathComponent("schedule-dark.png"))
        try render(RootView(store: scheduleStore), size: CGSize(width: 940, height: 680), dark: true, to: outDir?.appendingPathComponent("schedule-dark-940.png"))
        try render(RootView(store: scheduleDrawerStore), size: CGSize(width: 1200, height: 780), dark: true, to: outDir?.appendingPathComponent("schedule-drawer-dark.png"))
        try render(RootView(store: scheduleDrawerStore), size: CGSize(width: 1360, height: 780), dark: true, to: outDir?.appendingPathComponent("schedule-drawer-docked-dark.png"))
        try render(RootView(store: inboxStore), size: CGSize(width: 1180, height: 760), dark: false, to: outDir?.appendingPathComponent("inbox-light.png"))
        try render(RootView(store: reportsStore), size: CGSize(width: 1180, height: 760), dark: true, to: outDir?.appendingPathComponent("reports-dark.png"))
        try render(RootView(store: reportsStore), size: CGSize(width: 1040, height: 700), dark: true, to: outDir?.appendingPathComponent("reports-dark-1040.png"))
        try render(RootView(store: reportsStore), size: CGSize(width: 940, height: 680), dark: true, to: outDir?.appendingPathComponent("reports-dark-940.png"))
        try render(RootView(store: reportsDrawerStore), size: CGSize(width: 1360, height: 780), dark: true, to: outDir?.appendingPathComponent("reports-drawer-dark.png"))
        try render(DesktopWidgetBodyView(store: todayStore), size: VitalWidgetPlacement.size, dark: false, to: outDir?.appendingPathComponent("widget-light.png"))
        try render(StickyAlertBodyView(state: alertState, onOpen: { _ in }, onSnooze: { _ in }, onCompleteTask: { _, _ in }, onDismiss: { _ in }, onDismissAll: {}), size: StickyAlertController.panelSize, dark: true, to: outDir?.appendingPathComponent("sticky-alert-dark.png"))
        try render(SettingsView(store: todayStore), size: CGSize(width: 560, height: 680), dark: false, to: outDir?.appendingPathComponent("settings-light.png"))
        try render(SettingsView(store: todayStore), size: CGSize(width: 560, height: 680), dark: true, to: outDir?.appendingPathComponent("settings-dark.png"))
        try render(QuickCreateTaskSheet(store: todayStore), size: CGSize(width: 510, height: 152), dark: false, to: outDir?.appendingPathComponent("quick-create-light.png"))
        try render(QuickCreateTaskSheet(store: todayStore), size: CGSize(width: 510, height: 152), dark: true, to: outDir?.appendingPathComponent("quick-create-dark.png"))
    }

    private func render<V: View>(_ view: V, size: CGSize, dark: Bool, to fileURL: URL?) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = host.appearance
        window.contentView = host
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            XCTFail("Failed to allocate bitmap rep")
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG")
            return
        }
        XCTAssertGreaterThan(png.count, 512)
        if let fileURL {
            try png.write(to: fileURL)
        }
        window.close()
    }
}
