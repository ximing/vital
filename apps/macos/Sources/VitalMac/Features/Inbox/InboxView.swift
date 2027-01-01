import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct InboxView: View {
    @ObservedObject var store: VitalStore
    @State private var fontSize: CGFloat = 14.5
    @State private var searchText: String = ""
    @State private var isDropTargeted: Bool = false
    @State private var editingMode: Bool = false
    @State private var inboxEditorDirty: Bool = false
    @State private var showDiscardEditAlert: Bool = false
    @State private var pendingInboxSwitchId: String? = nil
    @State private var showTagPicker: Bool = false
    @State private var convertingItem: InboxItem?
    @FocusState private var searchFocused: Bool

    private var selectedItem: InboxItem? {
        if let detail = store.selectedInboxDetail, detail.id == store.selectedInboxId {
            return detail
        }
        guard let id = store.selectedInboxId else { return nil }
        return store.inboxItems.first(where: { $0.id == id })
    }

    private var visibleItems: [InboxItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.inboxItems }
        return store.inboxItems.filter {
            $0.title.lowercased().contains(q)
                || ($0.excerpt?.lowercased().contains(q) ?? false)
                || ($0.siteName?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let inspectorOpen = store.isInspectorOpen(in: .inbox)
            let listIdealWidth: CGFloat = inspectorOpen ? min(250, max(210, geo.size.width * 0.36)) : 300
            let readerWidth = max(0, geo.size.width - listIdealWidth)
            let compactBar = inspectorOpen || readerWidth < 540
            HStack(spacing: 0) {
                inboxListColumn
                    .frame(
                        minWidth: inspectorOpen ? 210 : 260,
                        idealWidth: listIdealWidth,
                        maxWidth: inspectorOpen ? 260 : 350
                    )
                    .background(Theme.canvas)

                Divider().overlay(Theme.hairline)

                inboxReaderColumn(compactBar: compactBar)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.surface)
            }
        }
        .taskInspectorDrawer(store: store, section: .inbox)
        .onReceive(NotificationCenter.default.publisher(for: .vitalFocusLocalSearch)) { _ in
            searchFocused = true
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .background(Theme.accent.opacity(0.06))
                    .overlay(
                        Text("松手保存链接/文本，或将图片/视频附件上传到收集箱")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(14)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                    )
                    .padding(12)
            }
        }
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .png, .jpeg, .tiff, .image], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
            return true
        }
        .onChange(of: store.selectedInboxId) { _, _ in
            editingMode = false
            inboxEditorDirty = false
            pendingInboxSwitchId = nil
            showTagPicker = false
            if store.isInspectorOpen(in: .inbox) {
                store.closeTaskInspector()
            }
        }
        .alert("放弃未保存的修改？", isPresented: $showDiscardEditAlert) {
            Button("继续编辑", role: .cancel) {
                pendingInboxSwitchId = nil
            }
            Button("放弃修改", role: .destructive) {
                let targetId = pendingInboxSwitchId
                pendingInboxSwitchId = nil
                inboxEditorDirty = false
                editingMode = false
                if let targetId {
                    Task { await store.selectInboxItem(targetId) }
                }
            }
        } message: {
            Text("当前收集条目的修改尚未保存，离开后修改内容将会丢失。")
        }
        .onChange(of: store.inboxFilter) { _, _ in
            if store.isInspectorOpen(in: .inbox) {
                store.closeTaskInspector()
            }
        }
        .onChange(of: store.inboxTagFilter) { _, _ in
            if store.isInspectorOpen(in: .inbox) {
                store.closeTaskInspector()
            }
        }
        .sheet(item: $convertingItem) { item in
            ConvertInboxSheet(item: item, store: store)
        }
    }

    private var inboxListColumn: some View {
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
                        store.showQuickCreateInbox = true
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
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(InboxFilterStatus.allCases) { status in
                            let active = store.inboxFilter == status
                            Button(status.label) {
                                if store.isInspectorOpen(in: .inbox) {
                                    store.closeTaskInspector()
                                }
                                store.inboxFilter = status
                                Task { await store.loadInbox(reset: true) }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Theme.accent : Theme.muted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(active ? Theme.selected : Theme.surface, in: Capsule())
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
            .padding(14)

            Divider().overlay(Theme.hairline)

            if store.loadingInbox && store.inboxItems.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if visibleItems.isEmpty {
                Spacer()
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
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(visibleItems) { item in
                            inboxRow(item)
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
                    .padding(10)
                }
            }
        }
    }

    private func tagFilterChip(id: String?, title: String) -> some View {
        let active = store.inboxTagFilter == id
        return Button(title) {
            if store.isInspectorOpen(in: .inbox) {
                store.closeTaskInspector()
            }
            store.inboxTagFilter = id
            Task { await store.loadInbox(reset: true) }
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: active ? .semibold : .regular))
        .foregroundStyle(active ? Theme.accent : Theme.tertiary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(active ? Theme.selected : Theme.surfaceMuted.opacity(0.6), in: Capsule())
    }

    private func requestExitEditing(switchToItemId: String?) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        if inboxEditorDirty {
            pendingInboxSwitchId = switchToItemId
            showDiscardEditAlert = true
        } else {
            editingMode = false
            inboxEditorDirty = false
            if let targetId = switchToItemId {
                Task { await store.selectInboxItem(targetId) }
            }
        }
    }

    private func inboxRow(_ item: InboxItem) -> some View {
        let active = store.selectedInboxId == item.id
        return Button {
            if store.selectedInboxId == item.id && editingMode {
                return
            }
            if editingMode {
                requestExitEditing(switchToItemId: item.id)
            } else {
                Task { await store.selectInboxItem(item.id) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    if item.status == "unread" {
                        Circle()
                            .fill(Theme.accent)
                            .frame(width: 6, height: 6)
                            .padding(.top, 5.5)
                    }
                    Text(item.title)
                        .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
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
                    if let dt = VitalDate.parseISO(item.capturedAt) {
                        Text(VitalDate.shortDate(dt, timeZone: store.userTimeZone))
                    }
                    Spacer()
                    Text(statusBadgeText(item.status))
                        .foregroundStyle(item.status == "converted" ? Theme.accent : Theme.tertiary)
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .vitalHover(cornerRadius: 10, active: active)
            .background(active ? Theme.selected : Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(active ? Theme.accent.opacity(0.35) : Theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(item.status == "later" ? "移回未读" : "稍后读") {
                Task { await store.updateInboxStatus(item, status: item.status == "later" ? "unread" : "later") }
            }
            Button(item.status == "archived" ? "取消归档" : "归档") {
                Task { await store.updateInboxStatus(item, status: item.status == "archived" ? "unread" : "archived") }
            }
            if item.status != "converted" {
                Button("转为待办…") {
                    convertingItem = item
                }
            } else if let tid = item.convertedTaskId {
                Button("查看关联待办") {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    Task { await store.openTaskInspector(taskId: tid, in: .inbox) }
                }
            }
            Divider()
            Button("删除", role: .destructive) {
                if store.isInspectorOpen(in: .inbox) {
                    store.closeTaskInspector()
                }
                Task { await store.deleteInboxItem(item) }
            }
        }
    }

    @ViewBuilder
    private func inboxReaderColumn(compactBar: Bool) -> some View {
        if let item = selectedItem {
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    if !compactBar {
                        Button(item.status == "later" ? "移回未读" : "稍后读") {
                            Task { await store.updateInboxStatus(item, status: item.status == "later" ? "unread" : "later") }
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                        Button(item.status == "archived" ? "取消归档" : "归档") {
                            Task { await store.updateInboxStatus(item, status: item.status == "archived" ? "unread" : "archived") }
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    Button {
                        if editingMode {
                            requestExitEditing(switchToItemId: nil)
                        } else {
                            editingMode = true
                        }
                    } label: {
                        Label(editingMode ? "取消编辑" : "编辑", systemImage: "pencil")
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(!editingMode && store.loadingInboxBody)

                    if !compactBar {
                        Button {
                            pickAndUploadAsset()
                        } label: {
                            if store.uploadingInboxAsset {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("传附件", systemImage: "paperclip")
                            }
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(store.uploadingInboxAsset || store.loadingInboxBody)
                    } else if store.uploadingInboxAsset {
                        ProgressView().controlSize(.small)
                    }

                    Spacer(minLength: 4)

                    if item.status == "converted", let taskId = item.convertedTaskId {
                        Button {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            Task { await store.openTaskInspector(taskId: taskId, in: .inbox) }
                        } label: {
                            Label("查看待办", systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    } else {
                        Button {
                            convertingItem = item
                        } label: {
                            Label("转待办", systemImage: "checklist")
                        }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    Menu {
                        if compactBar {
                            Button {
                                Task { await store.updateInboxStatus(item, status: item.status == "later" ? "unread" : "later") }
                            } label: {
                                Label(item.status == "later" ? "移回未读" : "稍后读", systemImage: "clock")
                            }
                            Button {
                                Task { await store.updateInboxStatus(item, status: item.status == "archived" ? "unread" : "archived") }
                            } label: {
                                Label(item.status == "archived" ? "取消归档" : "归档", systemImage: "archivebox")
                            }
                            Button {
                                pickAndUploadAsset()
                            } label: {
                                Label("传附件…", systemImage: "paperclip")
                            }
                            .disabled(store.uploadingInboxAsset || store.loadingInboxBody)
                            Divider()
                        }
                        if let rawURL = item.originalUrl, let safe = VitalProtocol.externalSafeURL(rawURL) {
                            Button {
                                NSWorkspace.shared.open(safe)
                            } label: {
                                Label("在浏览器打开原文", systemImage: "safari")
                            }
                            Divider()
                        }
                        Button("增大字号 (A+)") { fontSize = min(20, fontSize + 1) }
                        Button("减小字号 (A-)") { fontSize = max(12, fontSize - 1) }
                        Divider()
                        Button("删除收集条目", role: .destructive) {
                            if store.isInspectorOpen(in: .inbox) {
                                store.closeTaskInspector()
                            }
                            Task { await store.deleteInboxItem(item) }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 26)
                            .vitalHover(cornerRadius: 7)
                            .background(Theme.surfaceMuted, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                // Metadata bar: Thread & Tags
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Text("线程")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.tertiary)
                            .fixedSize()
                        VitalDropdown(
                            options: [VitalMenuOption(value: "", label: "未归属")]
                                + store.outcomes.map { VitalMenuOption(value: $0.id, label: $0.name, icon: "point.3.connected.trianglepath.dotted") },
                            selection: Binding(
                                get: { item.outcomeId ?? "" },
                                set: { next in
                                    Task {
                                        await store.updateInboxItem(item, fields: ["outcomeId": next.isEmpty ? NSNull() : next])
                                    }
                                }
                            ),
                            placeholder: "未归属",
                            fallbackLabel: "已关闭线程",
                            leadingIcon: "point.3.connected.trianglepath.dotted",
                            compact: true
                        )
                        .frame(width: compactBar ? 136 : 184)
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    Divider().frame(height: 14).overlay(Theme.hairline)

                    Button {
                        showTagPicker.toggle()
                    } label: {
                        Label("标签 (\(item.tagIds.count))", systemImage: "tag")
                            .font(.system(size: 11.5))
                            .foregroundStyle(showTagPicker ? Theme.accent : Theme.muted)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(item.tagIds, id: \.self) { tid in
                                if let tag = store.tags.first(where: { $0.id == tid }) {
                                    Text("#\(tag.name)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.accent)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Theme.selected, in: Capsule())
                                }
                            }
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

                if showTagPicker {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(store.tags) { tag in
                                let on = item.tagIds.contains(tag.id)
                                Button {
                                    var next = Set(item.tagIds)
                                    if on { next.remove(tag.id) } else { next.insert(tag.id) }
                                    Task { await store.updateInboxItem(item, fields: ["tagIds": Array(next)]) }
                                } label: {
                                    Text("\(on ? "✓ " : "")#\(tag.name)")
                                        .font(.system(size: 11.5))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(on ? Theme.selected : Theme.surfaceMuted, in: Capsule())
                                        .foregroundStyle(on ? Theme.accent : Theme.muted)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    }
                }

                Divider().overlay(Theme.hairline)

                if editingMode {
                    InboxEditorPane(
                        item: item,
                        initialBody: store.selectedInboxMarkdown.isEmpty ? (item.extractedText ?? "") : store.selectedInboxMarkdown,
                        store: store,
                        hasUnsavedChanges: $inboxEditorDirty,
                        onRequestCancel: {
                            pendingInboxSwitchId = nil
                            showDiscardEditAlert = true
                        },
                        onClose: {
                            inboxEditorDirty = false
                            editingMode = false
                        }
                    )
                    .id(item.id)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(item.title)
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(Theme.ink)
                                .textSelection(.enabled)

                            HStack(spacing: 12) {
                                if let site = item.siteName, !site.isEmpty {
                                    Label(site, systemImage: "globe")
                                }
                                if let byline = item.byline, !byline.isEmpty {
                                    Label(byline, systemImage: "person")
                                }
                                if let dt = VitalDate.parseISO(item.capturedAt) {
                                    Label(VitalDate.shortDateTime(dt, timeZone: store.userTimeZone), systemImage: "clock")
                                }
                            }
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)

                            Divider().overlay(Theme.hairline)

                            if store.loadingInboxBody {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("正在加载正文…")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Theme.muted)
                                }
                                .padding(.vertical, 16)
                            } else {
                                let body = store.selectedInboxMarkdown.isEmpty
                                    ? (item.extractedText ?? item.excerpt ?? "暂无正文内容。")
                                    : store.selectedInboxMarkdown
                                MarkdownDocumentView(
                                    markdown: body,
                                    fontSize: fontSize,
                                    embeds: store.localReportEmbeds(),
                                    assets: item.assets,
                                    resolveUploadURL: { attId in
                                        await store.resolveUploadURL(attachmentId: attId)
                                    },
                                    onOpenEntity: { kind, id in
                                        if kind == "task" {
                                            Task { await store.openTaskInspector(taskId: id, in: .inbox) }
                                        } else if kind == "inbox" {
                                            Task { await store.openInboxItemDeepLink(itemId: id) }
                                        }
                                    }
                                )
                            }

                            // Attachments / Images Gallery
                            if let assets = item.assets, !assets.isEmpty {
                                Divider().overlay(Theme.hairline).padding(.top, 8)
                                Text("附件（\(assets.count)）")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 280), spacing: 10)], spacing: 10) {
                                    ForEach(assets) { asset in
                                        assetCard(asset, item: item)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: 740, alignment: .leading)
                        .padding(.horizontal, compactBar ? 20 : 32)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 30))
                    .foregroundStyle(Theme.tertiary)
                Text("选择一条收集查看正文")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func assetCard(_ asset: InboxAsset, item: InboxItem) -> some View {
        let isImage = asset.mime.hasPrefix("image/")
        Button {
            Task {
                // Refresh presigned attachment URL before opening externally so expired links never 403.
                let freshURL = await store.resolveUploadURL(attachmentId: asset.attachmentId)
                    ?? asset.url.flatMap(VitalProtocol.externalSafeURL)
                if let url = freshURL {
                    NSWorkspace.shared.open(url)
                } else {
                    store.showToast("无法获取附件访问链接", isError: true)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                if isImage {
                    CachedRemoteImageView(
                        urlString: asset.url,
                        attachmentId: asset.attachmentId,
                        altText: asset.originalSrc,
                        maxWidth: 260,
                        maxHeight: 120,
                        resolveRefreshURL: { attId in
                            await store.resolveUploadURL(attachmentId: attId)
                        }
                    )
                    .frame(maxWidth: .infinity, minHeight: 100, maxHeight: 120)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: asset.mime.hasPrefix("video/") ? "film" : "paperclip")
                            .font(.system(size: 18))
                            .foregroundStyle(Theme.accent)
                        Text(asset.originalSrc)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(asset.originalSrc)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
            }
            .padding(8)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("在浏览器中打开") {
                Task {
                    let freshURL = await store.resolveUploadURL(attachmentId: asset.attachmentId)
                        ?? asset.url.flatMap(VitalProtocol.externalSafeURL)
                    if let url = freshURL {
                        NSWorkspace.shared.open(url)
                    } else {
                        store.showToast("无法获取附件访问链接", isError: true)
                    }
                }
            }
            Divider()
            Button("移除附件", role: .destructive) {
                Task { await store.deleteInboxAsset(item: item, attachmentId: asset.attachmentId) }
            }
        }
    }

    private func pickAndUploadAsset() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        var types: [UTType] = [.image, .mpeg4Movie, .quickTimeMovie]
        if let webm = UTType("org.webmproject.webm") {
            types.append(webm)
        }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task { await store.uploadAssetFilesToSelectedInbox(urls: urls) }
    }

    private func statusBadgeText(_ status: String) -> String {
        switch status {
        case "unread": return "未读"
        case "later": return "稍后读"
        case "archived": return "已归档"
        case "converted": return "已转待办"
        default: return status
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        // Process EVERY dropped provider sequentially/cleanly, resolving symlinks & preserving multi-file drops.
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        if !fileProviders.isEmpty {
            let group = DispatchGroup()
            let lock = NSLock()
            var collectedURLs: [URL] = []
            for p in fileProviders {
                group.enter()
                p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    if let url, url.isFileURL {
                        lock.lock()
                        collectedURLs.append(url)
                        lock.unlock()
                    }
                }
            }
            group.notify(queue: .main) {
                guard !collectedURLs.isEmpty else { return }
                let allMedia = collectedURLs.allSatisfy { url in
                    if let valid = VitalStore.validatedLocalFile(at: url) {
                        return VitalStore.supportedInboxAssetMimes.contains(valid.mime.lowercased())
                    }
                    return false
                }
                if selectedItem != nil && allMedia {
                    Task { await store.uploadAssetFilesToSelectedInbox(urls: collectedURLs) }
                } else {
                    store.handleSystemServiceCapture(text: nil, fileURLs: collectedURLs)
                }
            }
        }

        for provider in providers where !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            // Prioritize image representations over `.url` because browsers attach both when dragging web images.
            if provider.hasItemConformingToTypeIdentifier(UTType.png.identifier) {
                loadDroppedImage(provider, type: .png, mime: "image/png", ext: "png")
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.jpeg.identifier) {
                loadDroppedImage(provider, type: .jpeg, mime: "image/jpeg", ext: "jpg")
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.tiff.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.tiff.identifier) { data, _ in
                    guard let data, !data.isEmpty, data.count <= 40 * 1024 * 1024 else { return }
                    Task.detached(priority: .userInitiated) {
                        guard let rep = NSBitmapImageRep(data: data),
                              let png = rep.representation(using: .png, properties: [:]),
                              png.count <= 25 * 1024 * 1024 else { return }
                        let filename = "drop-\(Int(Date().timeIntervalSince1970)).png"
                        await MainActor.run {
                            if selectedItem != nil {
                                Task { await store.uploadAssetToSelectedInbox(data: png, mime: "image/png", filename: filename) }
                            } else {
                                store.quickCreatePendingMedia.append((png, "image/png", filename))
                                store.showQuickCreateInbox = true
                            }
                        }
                    }
                }
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    guard let url, !url.isFileURL else { return }
                    Task { @MainActor in
                        await store.captureInbox(title: "", url: url.absoluteString, markdown: nil)
                    }
                }
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.utf8PlainText.identifier, options: nil) { item, _ in
                    let str = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                    guard let str else { return }
                    Task { @MainActor in
                        store.handleSystemServiceCapture(text: str, fileURLs: [])
                    }
                }
                continue
            }
        }
    }

    private func loadDroppedImage(_ provider: NSItemProvider, type: UTType, mime: String, ext: String) {
        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
            guard let data, !data.isEmpty, data.count <= 25 * 1024 * 1024 else { return }
            let filename = "drop-\(Int(Date().timeIntervalSince1970))-\(Int.random(in: 100...999)).\(ext)"
            Task { @MainActor in
                if selectedItem != nil {
                    await store.uploadAssetToSelectedInbox(data: data, mime: mime, filename: filename)
                } else {
                    store.quickCreatePendingMedia.append((data, mime, filename))
                    store.showQuickCreateInbox = true
                }
            }
        }
    }
}

private struct ConvertInboxSheet: View {
    let item: InboxItem
    @ObservedObject var store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var taskTitle: String
    @State private var targetListId: String = ""
    @State private var saving: Bool = false

    init(item: InboxItem, store: VitalStore) {
        self.item = item
        self.store = store
        self._taskTitle = State(initialValue: item.title)
    }

    private var listOptions: [VitalMenuOption<String>] {
        let base = store.lists.map {
            VitalMenuOption(value: $0.id, label: $0.name, icon: $0.kind == "inbox" ? "tray" : "list.bullet")
        }
        return base.isEmpty ? [VitalMenuOption(value: "", label: "默认清单", icon: "tray")] : base
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("转为待办任务")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.ink)

            VStack(alignment: .leading, spacing: 5) {
                Text("任务标题")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                VitalTextField(placeholder: "任务标题", text: $taskTitle, autoFocus: true) {
                    submit()
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("目标清单")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                VitalDropdown(
                    options: listOptions,
                    selection: $targetListId,
                    placeholder: "默认清单",
                    leadingIcon: "tray"
                )
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button {
                    submit()
                } label: {
                    if saving { ProgressView().controlSize(.small).tint(Theme.onAccent) }
                    else { Text("转为待办 (⌘↵)") }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(Theme.surface)
        .tint(Theme.accent)
        .onAppear {
            targetListId = store.defaultInboxListUUID() ?? ""
        }
    }

    private func submit() {
        let clean = taskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !saving else { return }
        saving = true
        let listId = targetListId.isEmpty ? nil : targetListId
        Task {
            defer { saving = false }
            let ok = await store.convertInboxToTask(item, listId: listId, title: clean)
            if ok {
                dismiss()
            }
        }
    }
}

/// Isolated inbox article editor so typing never re-renders the sidebar list,
/// stays in edit mode if PATCH fails, and only sends `markdown` when body was actually modified.
private struct InboxEditorPane: View {
    let item: InboxItem
    let initialBody: String
    @ObservedObject var store: VitalStore
    @Binding var hasUnsavedChanges: Bool
    let onRequestCancel: () -> Void
    let onClose: () -> Void

    @State private var editTitle: String
    @State private var editBody: String
    @State private var saving: Bool = false

    init(
        item: InboxItem,
        initialBody: String,
        store: VitalStore,
        hasUnsavedChanges: Binding<Bool>,
        onRequestCancel: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.item = item
        self.initialBody = initialBody
        self.store = store
        self._hasUnsavedChanges = hasUnsavedChanges
        self.onRequestCancel = onRequestCancel
        self.onClose = onClose
        self._editTitle = State(initialValue: item.title)
        self._editBody = State(initialValue: initialBody)
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { editTitle },
            set: { next in
                editTitle = next
                hasUnsavedChanges = (next != item.title || editBody != initialBody)
            }
        )
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { editBody },
            set: { next in
                editBody = next
                hasUnsavedChanges = (editTitle != item.title || next != initialBody)
            }
        )
    }

    var body: some View {
        let inspectorOpen = store.isInspectorOpen(in: .inbox)
        VStack(alignment: .leading, spacing: 12) {
            TextField("标题", text: titleBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.ink)
            VitalMarkdownEditor(
                text: bodyBinding,
                documentId: "inbox:\(item.id)",
                defaultLiveMarkdown: store.liveMarkdownEditorEnabled,
                isOnline: store.online,
                fontSize: 14,
                placeholder: "编辑 Markdown 正文（⌘↵ 保存）…",
                isEditable: true,
                fitsContent: false,
                minHeight: 240,
                showToolbar: true,
                showSourceToggle: true,
                onOpenEntity: { kind, id in
                    if kind == "task" {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        Task { await store.openTaskInspector(taskId: id, in: .inbox) }
                    } else if kind == "inbox" {
                        store.openFromNotificationURL("/inbox/\(id)")
                    }
                },
                onOpenVitalURL: { store.openFromNotificationURL($0) },
                resolveUploadURL: { attId in
                    await store.resolveUploadURL(attachmentId: attId)
                },
                onUploadAttachment: { data, mime, name in
                    await store.uploadEditorAttachment(
                        data: data,
                        mime: mime,
                        filename: name,
                        ownerType: "inbox",
                        ownerId: item.id
                    )
                }
            )
            .id(item.id)
            HStack {
                Spacer()
                Button("取消") {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    if editTitle != item.title || editBody != initialBody {
                        hasUnsavedChanges = true
                        onRequestCancel()
                    } else {
                        hasUnsavedChanges = false
                        onClose()
                    }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(saving)
                Button {
                    commit()
                } label: {
                    if saving { ProgressView().controlSize(.small).tint(Theme.onAccent) }
                    else { Text(inspectorOpen ? "保存修改" : "保存修改 (⌘↵)") }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(inspectorOpen ? nil : KeyboardShortcut(.return, modifiers: .command))
                .disabled(saving || editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            hasUnsavedChanges = (editTitle != item.title || editBody != initialBody)
        }
        .onDisappear {
            hasUnsavedChanges = false
        }
    }

    private func commit() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        let cleanTitle = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !saving else { return }
        if cleanTitle == item.title && editBody == initialBody {
            hasUnsavedChanges = false
            onClose()
            return
        }
        var fields: [String: Any] = ["title": cleanTitle]
        // Only send `markdown` when the user actually changed the body, preventing accidental body erasure.
        if editBody != initialBody {
            fields["markdown"] = editBody
        }
        saving = true
        Task {
            defer { saving = false }
            let ok = await store.updateInboxItem(item, fields: fields)
            if ok {
                hasUnsavedChanges = false
                onClose()
            }
        }
    }
}
