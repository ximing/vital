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
        HStack(spacing: 0) {
            navigationRail
            Divider().overlay(Theme.hairline)
            sectionContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.canvas)
    }

    private var navigationRail: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Top safe spacing for macOS traffic lights
            HStack(spacing: 9) {
                VitalBrandMark(size: 24, cornerRadius: 6)
                if !store.sidebarCollapsed {
                    Text("Vital")
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Theme.ink)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, store.sidebarCollapsed ? 12 : 14)
            .padding(.top, 34)
            .padding(.bottom, 10)

            // Primary sections
            ForEach(AppSection.allCases) { section in
                railItem(
                    icon: section.systemImage,
                    title: section.title,
                    active: store.activeSection == section,
                    badge: badgeFor(section)
                ) {
                    store.activeSection = section
                    Task { await store.refreshActiveSection() }
                }
            }

            Divider().overlay(Theme.hairline).padding(.horizontal, 10).padding(.vertical, 6)

            railItem(icon: "magnifyingglass", title: "命令面板 (⌘K)", active: false, badge: nil) {
                store.showCommandPalette = true
            }
            railItem(icon: "plus.circle", title: "新建任务 (⌘N)", active: false, badge: nil) {
                store.showQuickCreateTask = true
            }
            railItem(icon: "tray.and.arrow.down", title: "快速收集 (⌘⇧N)", active: false, badge: nil) {
                store.showQuickCreateInbox = true
            }

            Spacer()

            // Bottom utility rail
            VStack(spacing: 4) {
                if !store.offlineQueue.isEmpty {
                    railItem(
                        icon: "icloud.and.arrow.up",
                        title: "待补传 (\(store.offlineQueue.count))",
                        active: false,
                        badge: store.offlineQueue.count
                    ) {
                        Task { await store.flushOfflineQueue() }
                    }
                }

                railItem(icon: "safari", title: "打开网页版", active: false, badge: nil) {
                    store.openWebInBrowser()
                }

                railItem(
                    icon: store.sidebarCollapsed ? "sidebar.left" : "sidebar.leading",
                    title: store.sidebarCollapsed ? "展开侧栏" : "收起侧栏",
                    active: false,
                    badge: nil
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        store.sidebarCollapsed.toggle()
                    }
                }

                railItem(icon: "gearshape", title: "设置 (⌘,)", active: false, badge: nil) {
                    store.onOpenSettings?()
                }
            }
            .padding(.bottom, 12)
        }
        .frame(width: store.sidebarCollapsed ? 56 : 186)
        .background(Theme.surface)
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

    private func railItem(icon: String, title: String, active: Bool, badge: Int?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Theme.accent : Theme.muted)
                    .frame(width: 18)
                if !store.sidebarCollapsed {
                    Text(title)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Theme.accent : Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let badge {
                        Text("\(badge)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(active ? Theme.accent : Theme.tertiary)
                    }
                }
            }
            .padding(.horizontal, store.sidebarCollapsed ? 0 : 11)
            .frame(maxWidth: .infinity, minHeight: 33, alignment: store.sidebarCollapsed ? .center : .leading)
            .background(active ? Theme.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .leading) {
                if active && !store.sidebarCollapsed {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.accent)
                        .frame(width: 3, height: 18)
                        .padding(.leading, 2)
                }
            }
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(store.sidebarCollapsed ? title : "")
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
