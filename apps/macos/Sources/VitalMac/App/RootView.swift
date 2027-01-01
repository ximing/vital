import SwiftUI

struct RootView: View {
    @ObservedObject var store: VitalStore

    var body: some View {
        ZStack(alignment: .bottom) {
            if store.isAuthenticated {
                workspaceLayout
            } else {
                AuthView(store: store)
            }

            if let toast = store.toast {
                ToastBannerView(toast: toast) {
                    store.toast = nil
                }
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: store.toast)
        .tint(Theme.accent)
        .sheet(isPresented: $store.showCommandPalette) {
            CommandPaletteView(store: store)
        }
        .sheet(isPresented: $store.showQuickCreateTask) {
            QuickCreateTaskSheet(store: store)
        }
        .sheet(isPresented: $store.showQuickCreateInbox) {
            QuickCreateInboxSheet(store: store)
        }
    }

    private var workspaceLayout: some View {
        GeometryReader { geo in
            let effectiveCollapsed = store.sidebarCollapsed || geo.size.width < 1040
            HStack(spacing: 0) {
                navigationRail(collapsed: effectiveCollapsed)
                Divider().overlay(Theme.hairline)
                VStack(spacing: 0) {
                    if !store.online {
                        HStack(spacing: 8) {
                            Image(systemName: "wifi.slash")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.warning)
                            Text("当前网络离线，本地修改与打卡将暂存，恢复网络后自动补传。")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink)
                            Spacer()
                            if !store.offlineQueue.isEmpty {
                                Text("待补传 \(store.offlineQueue.count) 条")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Theme.warning)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Theme.surface, in: Capsule())
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Theme.warningSoft)
                        Divider().overlay(Theme.hairline)
                    }
                    sectionContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.canvas)
        }
    }

    private func navigationRail(collapsed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // Top safe spacing for macOS traffic lights
            HStack(spacing: 9) {
                VitalBrandMark(size: 24, cornerRadius: 6)
                if !collapsed {
                    Text("Vital")
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Theme.ink)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, collapsed ? 12 : 14)
            .padding(.top, 34)
            .padding(.bottom, 10)

            // Primary sections
            ForEach(AppSection.allCases) { section in
                railItem(
                    icon: section.systemImage,
                    title: section.title,
                    active: store.activeSection == section,
                    badge: badgeFor(section),
                    hasDraftDot: section == .inbox && !store.inboxDrafts.isEmpty,
                    collapsed: collapsed
                ) {
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    store.activeSection = section
                    Task { await store.refreshActiveSection() }
                }
            }

            Divider().overlay(Theme.hairline).padding(.horizontal, 10).padding(.vertical, 6)

            railItem(icon: "magnifyingglass", title: "命令面板", shortcut: "⌘K", active: false, badge: nil, collapsed: collapsed) {
                store.showCommandPalette = true
            }
            railItem(icon: "plus.circle", title: "新建任务", shortcut: "⌘N", active: false, badge: nil, collapsed: collapsed) {
                store.showQuickCreateTask = true
            }
            railItem(icon: "tray.and.arrow.down", title: "快速收集", shortcut: "⌘⇧N", active: false, badge: nil, collapsed: collapsed) {
                store.showQuickCreateInbox = true
            }

            Spacer()

            // Bottom utility rail
            VStack(spacing: 4) {
                if !store.offlineQueue.isEmpty {
                    railItem(
                        icon: "icloud.and.arrow.up",
                        title: "待补传",
                        active: false,
                        badge: store.offlineQueue.count,
                        collapsed: collapsed
                    ) {
                        Task { await store.flushOfflineQueue(force: true) }
                    }
                }

                railItem(icon: "safari", title: "打开网页版", active: false, badge: nil, collapsed: collapsed) {
                    store.openWebInBrowser()
                }

                railItem(
                    icon: collapsed ? "sidebar.left" : "sidebar.leading",
                    title: collapsed ? "展开侧栏" : "收起侧栏",
                    active: false,
                    badge: nil,
                    collapsed: collapsed
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        store.sidebarCollapsed.toggle()
                    }
                }

                railItem(icon: "gearshape", title: "设置", shortcut: "⌘,", active: false, badge: nil, collapsed: collapsed) {
                    store.onOpenSettings?()
                }
            }
            .padding(.bottom, 12)
        }
        .frame(width: collapsed ? 56 : 186)
        .background(Theme.railSurface)
    }

    private func badgeFor(_ section: AppSection) -> Int? {
        switch section {
        case .today:
            let c = store.widget.todayRemainingCount
            return c > 0 ? c : nil
        case .inbox:
            let c = store.todayDashboard?.pulse.inboxPending ?? 0
            return c > 0 ? c : nil
        default:
            return nil
        }
    }

    private func railItem(
        icon: String,
        title: String,
        shortcut: String? = nil,
        active: Bool,
        badge: Int?,
        hasDraftDot: Bool = false,
        collapsed: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let collapsedHelp: String = {
            let draftSuffix = hasDraftDot ? " · 有未保存草稿" : ""
            if let shortcut { return "\(title) (\(shortcut))\(draftSuffix)" }
            if let badge { return "\(title) (\(badge))\(draftSuffix)" }
            return "\(title)\(draftSuffix)"
        }()
        return Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Theme.accent : Theme.muted)
                    .frame(width: 18)
                    .overlay(alignment: .topTrailing) {
                        if collapsed && hasDraftDot {
                            Circle()
                                .fill(Theme.warning)
                                .frame(width: 6, height: 6)
                                .offset(x: 3, y: -2)
                        }
                    }
                if !collapsed {
                    Text(title)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Theme.accent : Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if hasDraftDot {
                        Circle()
                            .fill(Theme.warning)
                            .frame(width: 6, height: 6)
                            .help("存在未保存的收集草稿")
                    }
                    if let badge {
                        Text("\(badge)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(active ? Theme.accent : Theme.tertiary)
                    } else if let shortcut {
                        Text(shortcut)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
            }
            .padding(.leading, collapsed ? 0 : 12)
            .padding(.trailing, collapsed ? 0 : 10)
            .frame(maxWidth: .infinity, minHeight: 33, alignment: collapsed ? .center : .leading)
            .vitalHover(cornerRadius: 8, active: active)
            .overlay(alignment: .leading) {
                if active && !collapsed {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Theme.accent)
                        .frame(width: 3, height: 16)
                        .padding(.leading, 4)
                }
            }
            .overlay {
                if active && collapsed {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.accent.opacity(0.28), lineWidth: 1)
                }
            }
            .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .help(collapsed ? collapsedHelp : "")
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch store.activeSection {
        case .today:
            TodayView(store: store)
        case .todos:
            TodosView(store: store)
        case .schedule:
            ScheduleView(store: store)
        case .inbox:
            InboxView(store: store)
        case .habits:
            HabitsView(store: store)
        case .reports:
            ReportsView(store: store)
        }
    }
}
