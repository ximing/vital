import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct InboxEntityHydrationKey: Equatable {
    let itemId: String
    let online: Bool
    let markdown: String
}

struct InboxReaderColumnView: View {
    let store: VitalStore
    let compactBar: Bool
    @Binding var editingMode: Bool
    @Binding var inboxEditorDirty: Bool
    let onExitEditing: () -> Void
    let onRequestDiscardEdit: () -> Void
    let onUpdateStatus: (InboxItem, String) -> Void
    let onUpdateTags: (InboxItem, [String], Bool) -> Void
    let onConvertToTask: (InboxItem) -> Void
    let onDeleteItem: (InboxItem) -> Void
    let onOpenInboxDeepLink: (String) -> Void
    let onOpenVitalURL: (String) -> Void

    @State private var fontSize: CGFloat = 14.5
    @State private var showTagPicker: Bool = false

    private var selectedItem: InboxItem? {
        if let detail = store.selectedInboxDetail, detail.id == store.selectedInboxId {
            return detail
        }
        guard let id = store.selectedInboxId else { return nil }
        return store.inboxItems.first(where: { $0.id == id })
    }

    private func isBodyReady(for itemId: String) -> Bool {
        store.loadedInboxBodyId == itemId && !store.loadingInboxBody
    }

    var body: some View {
        Group {
            if let item = selectedItem {
                VStack(spacing: 0) {
                    HStack(spacing: 7) {
                        if !compactBar {
                            Button(item.status == "later" ? "移回未读" : "稍后读") {
                                let nextStatus = item.status == "later" ? "unread" : "later"
                                onUpdateStatus(item, nextStatus)
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                            Button(item.status == "archived" ? "取消归档" : "归档") {
                                let nextStatus = item.status == "archived" ? "unread" : "archived"
                                onUpdateStatus(item, nextStatus)
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        Button {
                            if editingMode {
                                onExitEditing()
                            } else if isBodyReady(for: item.id) {
                                VitalMarkdownEditorRegistry.commitActiveIME()
                                editingMode = true
                            }
                        } label: {
                            Label(editingMode ? "取消编辑" : "编辑", systemImage: "pencil")
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(!editingMode && !isBodyReady(for: item.id))

                        if !compactBar {
                            Button {
                                pickAndUploadAsset(itemId: item.id)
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
                                VitalMarkdownEditorRegistry.commitActiveIME()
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
                                onConvertToTask(item)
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
                                    let nextStatus = item.status == "later" ? "unread" : "later"
                                    onUpdateStatus(item, nextStatus)
                                } label: {
                                    Label(item.status == "later" ? "移回未读" : "稍后读", systemImage: "clock")
                                }
                                Button {
                                    let nextStatus = item.status == "archived" ? "unread" : "archived"
                                    onUpdateStatus(item, nextStatus)
                                } label: {
                                    Label(item.status == "archived" ? "取消归档" : "归档", systemImage: "archivebox")
                                }
                                Button {
                                    pickAndUploadAsset(itemId: item.id)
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
                                onDeleteItem(item)
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                                .frame(width: 28, height: 26)
                                .vitalHover(cornerRadius: 7)
                                .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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

                        VitalDivider(style: .subtle, axis: .vertical).frame(height: 12)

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
                                        let nextTagIds = Array(next)
                                        let requiresGuard = editingMode && store.inboxTagFilter == tag.id && on
                                        onUpdateTags(item, nextTagIds, requiresGuard)
                                    } label: {
                                        Text("\(on ? "✓ " : "")#\(tag.name)")
                                            .font(.system(size: 11.5))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(on ? Theme.selected : Theme.surfaceSubtle, in: Capsule())
                                            .foregroundStyle(on ? Theme.accent : Theme.muted)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                        }
                    }

                    if editingMode && isBodyReady(for: item.id) {
                        InboxEditorPane(
                            item: item,
                            initialBody: store.selectedInboxMarkdown.isEmpty ? (item.extractedText ?? "") : store.selectedInboxMarkdown,
                            store: store,
                            hasUnsavedChanges: $inboxEditorDirty,
                            onRequestCancel: onRequestDiscardEdit,
                            onOpenInboxEntity: onOpenInboxDeepLink,
                            onOpenVitalURL: onOpenVitalURL,
                            onClose: {
                                guard store.selectedInboxId == item.id else { return }
                                inboxEditorDirty = false
                                editingMode = false
                            }
                        )
                        .id("\(store.sessionGeneration):\(item.id)")
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 22) {
                                VStack(alignment: .leading, spacing: 10) {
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
                                }

                                if store.loadingInboxBody {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text("正在加载正文…")
                                            .font(.system(size: 13))
                                            .foregroundStyle(Theme.muted)
                                    }
                                    .padding(.vertical, 16)
                                } else {
                                    if !isBodyReady(for: item.id) {
                                        HStack {
                                            Text("正文加载不完整，当前仅可预览。")
                                                .foregroundStyle(Theme.warning)
                                            Button("重新加载") {
                                                Task { await store.selectInboxItem(item.id) }
                                            }
                                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                                        }
                                        .font(.system(size: 13))
                                    }
                                    let body = store.selectedInboxMarkdown.isEmpty
                                        ? (item.extractedText ?? (isBodyReady(for: item.id) ? nil : item.excerpt) ?? "暂无正文内容。")
                                        : store.selectedInboxMarkdown
                                    MarkdownDocumentView(
                                        markdown: body,
                                        fontSize: fontSize,
                                        assets: item.assets,
                                        resolveEntity: { kind, id in
                                            store.resolvedEntityChip(kind: kind, id: id)
                                        },
                                        resolveUploadURL: { attId in
                                            await store.resolveUploadURL(attachmentId: attId)
                                        },
                                        onOpenEntity: { kind, id in
                                            if kind == "task" {
                                                Task { await store.openTaskInspector(taskId: id, in: .inbox) }
                                            } else if kind == "inbox" {
                                                Task { await store.openInboxItemDeepLink(itemId: id) }
                                            }
                                        },
                                        onOpenVitalURL: { routePath in
                                            store.openFromNotificationURL(routePath)
                                        }
                                    )
                                    .task(id: InboxEntityHydrationKey(itemId: item.id, online: store.online, markdown: body)) {
                                        let entities = VitalWikiLinkResolver.extractEntities(from: body)
                                        if !entities.isEmpty {
                                            store.hydrateEntityTitles(for: entities.map { (kind: $0.kind, id: $0.id) })
                                        }
                                    }
                                }

                                // Attachments / Images Gallery
                                if let assets = item.assets, !assets.isEmpty {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("附件（\(assets.count)）")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(Theme.ink)
                                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 280), spacing: 10)], spacing: 10) {
                                            ForEach(assets) { asset in
                                                assetCard(asset, item: item)
                                            }
                                        }
                                    }
                                    .padding(.top, 4)
                                }
                            }
                            .frame(maxWidth: 740, alignment: .leading)
                            .padding(.horizontal, compactBar ? 20 : 32)
                            .padding(.top, 20)
                            .padding(.bottom, 28)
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
        .onChange(of: store.selectedInboxId) { _, _ in
            showTagPicker = false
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
            .vitalHover(cornerRadius: 10)
            .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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

    private func pickAndUploadAsset(itemId: String) {
        let generation = store.sessionGeneration
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        var types: [UTType] = [.image, .mpeg4Movie, .quickTimeMovie]
        if let webm = UTType("org.webmproject.webm") {
            types.append(webm)
        }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        guard generation == store.sessionGeneration else { return }
        let media = panel.urls.compactMap { VitalStore.validatedLocalFile(at: $0) }
        if media.count < panel.urls.count {
            store.showToast("已跳过 \(panel.urls.count - media.count) 个超 25MB 或不可读文件", isError: true)
        }
        Task { await store.receiveInboxMedia(media, itemId: itemId, generation: generation) }
    }
}
