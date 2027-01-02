import SwiftUI

struct RootView: View {
    let store: VitalStore

    var body: some View {
        ZStack(alignment: .bottom) {
            if store.isAuthenticated {
                RootWorkspaceLayout(store: store).id(store.sessionGeneration)
            } else {
                AuthView(store: store)
            }

            RootToastOverlayView(store: store)
        }
        .tint(Theme.accent)
        .modifier(RootSheetsModifier(store: store))
        .environment(\.openURL, OpenURLAction { url in
            let scheme = url.scheme?.lowercased()
            if scheme == VitalProtocol.urlScheme {
                if VitalProtocol.extractOidcCode(from: url) == nil {
                    store.openFromNotificationURL(url.absoluteString)
                }
                return .handled
            }
            if scheme == "mailto" {
                return .systemAction
            }
            if let safe = VitalProtocol.externalSafeURL(url.absoluteString) {
                return .systemAction(safe)
            }
            return .handled
        })
    }
}

private struct RootToastOverlayView: View {
    let store: VitalStore

    var body: some View {
        ZStack(alignment: .bottom) {
            if let toast = store.toast {
                ToastBannerView(toast: toast) {
                    store.toast = nil
                }
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.easeOut(duration: 0.18), value: store.toast)
    }
}

private struct RootSheetsModifier: ViewModifier {
    @Bindable var store: VitalStore

    func body(content: Content) -> some View {
        content
            .sheet(item: $store.activeRootSheet) { sheet in
                switch sheet {
                case .commandPalette:
                    CommandPaletteView(store: store)
                case .quickCreateTask:
                    QuickCreateTaskSheet(store: store)
                case .quickCreateInbox:
                    QuickCreateInboxSheet(store: store)
                }
            }
    }
}

private struct RootWorkspaceLayout: View {
    let store: VitalStore

    var body: some View {
        GeometryReader { geo in
            let effectiveCollapsed = store.sidebarCollapsed || geo.size.width < 1040
            HStack(spacing: 0) {
                RootNavigationRailView(store: store, collapsed: effectiveCollapsed)
                VitalDivider(style: .pane, axis: .vertical)
                VStack(spacing: 0) {
                    RootOfflineBannerView(store: store)
                    RootSectionContentView(store: store)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.canvas)
        }
    }
}

private struct RootOfflineBannerView: View {
    let store: VitalStore

    var body: some View {
        if !store.online {
            VStack(spacing: 0) {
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
                VitalDivider(style: .subtle, axis: .horizontal)
            }
        }
    }
}

private struct RootNavigationRailView: View {
    let store: VitalStore
    let collapsed: Bool

    var body: some View {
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
                    hasDraftDot: section == .inbox && !store.inboxDraftIds.isEmpty,
                    collapsed: collapsed
                ) {
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    if store.activeSection != section {
                        store.activeSection = section
                    }
                    Task { await store.refreshActiveSection() }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                railItem(icon: "magnifyingglass", title: "命令面板", shortcut: "⌘K", active: false, badge: nil, collapsed: collapsed) {
                    store.presentRootSheet(.commandPalette)
                }
                railItem(icon: "plus.circle", title: "新建任务", shortcut: "⌘N", active: false, badge: nil, collapsed: collapsed) {
                    store.presentRootSheet(.quickCreateTask)
                }
                railItem(icon: "tray.and.arrow.down", title: "快速收集", shortcut: "⌘⇧N", active: false, badge: nil, collapsed: collapsed) {
                    store.presentRootSheet(.quickCreateInbox)
                }
            }
            .padding(.top, 10)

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
            let c = store.widget.inboxPendingCount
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
                        .frame(width: 2.5, height: 15)
                        .padding(.leading, 4)
                }
            }
            .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(collapsed ? collapsedHelp : "")
    }
}

private struct RootSectionContentView: View {
    let store: VitalStore

    var body: some View {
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
