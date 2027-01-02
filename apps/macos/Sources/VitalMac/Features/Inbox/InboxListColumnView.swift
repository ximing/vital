import AppKit
import SwiftUI

@MainActor
final class InboxDateCache {
    private var timeZoneId: String = ""
    private var cache: [String: String] = [:]

    func shortDate(for iso: String, timeZone: TimeZone) -> String? {
        let tzId = timeZone.identifier
        if timeZoneId != tzId {
            timeZoneId = tzId
            cache.removeAll(keepingCapacity: true)
        }
        if let hit = cache[iso] {
            return hit.isEmpty ? nil : hit
        }
        if cache.count >= 500 {
            cache.removeAll(keepingCapacity: true)
        }
        let formatted = VitalDate.parseISO(iso).map { VitalDate.shortDate($0, timeZone: timeZone) } ?? ""
        cache[iso] = formatted
        return formatted.isEmpty ? nil : formatted
    }
}

struct InboxListColumnView: View {
    let store: VitalStore
    let onSelectItem: (String) -> Void
    let onChangeFilter: (InboxFilterStatus) -> Void
    let onChangeTagFilter: (String?) -> Void
    let onUpdateStatus: (InboxItem, String) -> Void
    let onConvertToTask: (InboxItem) -> Void
    let onDeleteItem: (InboxItem) -> Void

    @State private var searchText: String = ""
    @State private var dateCache = InboxDateCache()
    @FocusState private var searchFocused: Bool

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleItems: [InboxItem] {
        let q = trimmedSearch
        guard !q.isEmpty else { return store.inboxItems }
        return store.inboxItems.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || ($0.excerpt?.localizedCaseInsensitiveContains(q) ?? false)
                || ($0.siteName?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        let selectedId = store.selectedInboxId
        let draftIds = store.inboxDraftIds
        let timeZone = store.userTimeZone
        let trimmed = trimmedSearch
        let items = visibleItems

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("收集箱")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Button {
                        store.quickCreateInitialText = ""
                        store.quickCreatePendingMedia = []
                        store.presentRootSheet(.quickCreateInbox)
                    } label: {
                        Label("收集", systemImage: "plus")
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                    TextField("筛选收集条目…（⌘F）", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($searchFocused)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(InboxFilterStatus.allCases) { status in
                            let active = store.inboxFilter == status
                            Button {
                                onChangeFilter(status)
                            } label: {
                                Text(status.label)
                                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                                    .foregroundStyle(active ? Theme.accent : Theme.muted)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .vitalHover(cornerRadius: 12, active: active)
                                    .background(active ? Theme.selected : Theme.surfaceSubtle, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !store.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            tagFilterChip(id: nil, title: "全部标签")
                            ForEach(store.tags) { tag in
                                tagFilterChip(id: tag.id, title: "#\(tag.name)")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 12)

            if store.loadingInbox && store.inboxItems.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if items.isEmpty {
                Spacer()
                if !trimmed.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 26))
                            .foregroundStyle(Theme.tertiary)
                        Text("已加载的 \(store.inboxItems.count) 条中没有匹配「\(trimmed)」")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                        HStack(spacing: 8) {
                            Button("清除筛选") {
                                searchText = ""
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                            if store.inboxNextCursor != nil {
                                Button {
                                    Task { await store.loadInbox(reset: false) }
                                } label: {
                                    if store.loadingInbox {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text("加载更多")
                                    }
                                }
                                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                                .disabled(store.loadingInbox)
                            }
                        }
                        Button("全局搜索 (⌘K)") {
                            store.presentRootSheet(.commandPalette)
                        }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 28))
                            .foregroundStyle(Theme.tertiary)
                        Text("这里还没有收集条目")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.muted)
                        Text("按 ⌘⇧N 或直接拖入文本、链接、图片与视频")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(items) { item in
                            InboxRowView(
                                item: item,
                                isSelected: selectedId == item.id,
                                hasDraft: draftIds.contains(item.id),
                                capturedDateText: dateCache.shortDate(for: item.capturedAt, timeZone: timeZone),
                                onSelect: { onSelectItem(item.id) },
                                onUpdateStatus: { nextStatus in onUpdateStatus(item, nextStatus) },
                                onConvertToTask: { onConvertToTask(item) },
                                onOpenConvertedTask: { taskId in
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    Task { await store.openTaskInspector(taskId: taskId, in: .inbox) }
                                },
                                onDelete: { onDeleteItem(item) }
                            )
                            .equatable()
                        }
                        if store.inboxNextCursor != nil {
                            Color.clear
                                .frame(height: 1)
                                .onAppear {
                                    if !store.loadingInbox {
                                        Task { await store.loadInbox(reset: false) }
                                    }
                                }
                            if store.loadingInbox {
                                ProgressView().controlSize(.small).padding(.vertical, 8)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vitalFocusLocalSearch)) { _ in
            searchFocused = true
        }
    }

    private func tagFilterChip(id: String?, title: String) -> some View {
        let active = store.inboxTagFilter == id
        return Button {
            onChangeTagFilter(id)
        } label: {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Theme.accent : Theme.muted)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .vitalHover(cornerRadius: 12, active: active)
                .background(active ? Theme.selected : Theme.surfaceSubtle, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct InboxRowView: View, Equatable {
    let item: InboxItem
    let isSelected: Bool
    let hasDraft: Bool
    let capturedDateText: String?
    let onSelect: () -> Void
    let onUpdateStatus: (String) -> Void
    let onConvertToTask: () -> Void
    let onOpenConvertedTask: (String) -> Void
    let onDelete: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item
            && lhs.isSelected == rhs.isSelected
            && lhs.hasDraft == rhs.hasDraft
            && lhs.capturedDateText == rhs.capturedDateText
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    if item.status == "unread" {
                        Circle()
                            .fill(Theme.accent)
                            .frame(width: 6, height: 6)
                            .padding(.top, 5.5)
                    }
                    Text(item.title)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if hasDraft {
                        Spacer(minLength: 4)
                        Text("草稿")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.warning)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.warningSoft, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if let excerpt = item.excerpt, !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                HStack(spacing: 8) {
                    if let site = item.siteName, !site.isEmpty {
                        Text(site).lineLimit(1)
                    }
                    if let assets = item.assets, !assets.isEmpty {
                        Label("\(assets.count)", systemImage: "paperclip")
                    }
                    if let capturedDateText {
                        Text(capturedDateText)
                    }
                    Spacer()
                    Text(Self.statusBadgeText(item.status))
                        .foregroundStyle(item.status == "converted" ? Theme.accent : Theme.tertiary)
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .vitalHover(cornerRadius: 9, active: isSelected)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(item.status == "later" ? "移回未读" : "稍后读") {
                onUpdateStatus(item.status == "later" ? "unread" : "later")
            }
            Button(item.status == "archived" ? "取消归档" : "归档") {
                onUpdateStatus(item.status == "archived" ? "unread" : "archived")
            }
            if item.status != "converted" {
                Button("转为待办…") {
                    onConvertToTask()
                }
            } else if let tid = item.convertedTaskId {
                Button("查看关联待办") {
                    onOpenConvertedTask(tid)
                }
            }
            Divider()
            Button("删除", role: .destructive) {
                onDelete()
            }
        }
    }

    private static func statusBadgeText(_ status: String) -> String {
        switch status {
        case "unread": return "未读"
        case "later": return "稍后读"
        case "archived": return "已归档"
        case "converted": return "已转待办"
        default: return status
        }
    }
}
