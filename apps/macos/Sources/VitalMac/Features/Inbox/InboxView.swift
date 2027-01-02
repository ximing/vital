import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct InboxView: View {
    private enum PendingInboxAction {
        case exitEditing
        case switchItem(String)
        case openInboxDeepLink(String)
        case openVitalURL(String)
        case changeFilter(InboxFilterStatus)
        case changeTagFilter(String?)
        case updateTags(InboxItem, [String])
        case updateStatus(InboxItem, String)
        case convertToTask(InboxItem)
        case deleteItem(InboxItem)
    }

    let store: VitalStore
    @State private var isDropTargeted: Bool = false
    @State private var editingMode: Bool = false
    @State private var inboxEditorDirty: Bool = false
    @State private var showDiscardEditAlert: Bool = false
    @State private var pendingInboxAction: PendingInboxAction? = nil
    @State private var convertingItem: InboxItem?

    private var isCurrentEditorDirty: Bool {
        guard editingMode, let currentId = store.selectedInboxId else { return false }
        return inboxEditorDirty || store.loadInboxDraft(itemId: currentId) != nil
    }

    private var selectedItem: InboxItem? {
        if let detail = store.selectedInboxDetail, detail.id == store.selectedInboxId {
            return detail
        }
        guard let id = store.selectedInboxId else { return nil }
        return store.inboxItems.first(where: { $0.id == id })
    }

    var body: some View {
        GeometryReader { geo in
            let inspectorOpen = store.isInspectorOpen(in: .inbox)
            let listIdealWidth: CGFloat = inspectorOpen ? min(250, max(210, geo.size.width * 0.36)) : 300
            let readerWidth = max(0, geo.size.width - listIdealWidth)
            let compactBar = inspectorOpen || readerWidth < 540
            HStack(spacing: 0) {
                InboxListColumnView(
                    store: store,
                    onSelectItem: { itemId in
                        if store.selectedInboxId == itemId && editingMode {
                            return
                        }
                        if editingMode {
                            guardOrPerform(.switchItem(itemId))
                        } else {
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            Task { await store.selectInboxItem(itemId) }
                        }
                    },
                    onChangeFilter: { status in
                        if editingMode {
                            guard status != store.inboxFilter else { return }
                            guardOrPerform(.changeFilter(status))
                        } else {
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            if store.isInspectorOpen(in: .inbox) {
                                store.closeTaskInspector()
                            }
                            store.inboxFilter = status
                            Task { await store.loadInbox(reset: true) }
                        }
                    },
                    onChangeTagFilter: { id in
                        if editingMode {
                            guard id != store.inboxTagFilter else { return }
                            guardOrPerform(.changeTagFilter(id))
                        } else {
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            if store.isInspectorOpen(in: .inbox) {
                                store.closeTaskInspector()
                            }
                            store.inboxTagFilter = id
                            Task { await store.loadInbox(reset: true) }
                        }
                    },
                    onUpdateStatus: { item, nextStatus in
                        if editingMode && item.id == store.selectedInboxId {
                            guardOrPerform(.updateStatus(item, nextStatus))
                        } else {
                            Task { await store.updateInboxStatus(item, status: nextStatus) }
                        }
                    },
                    onConvertToTask: { item in
                        if editingMode && item.id == store.selectedInboxId {
                            guardOrPerform(.convertToTask(item))
                        } else {
                            convertingItem = item
                        }
                    },
                    onDeleteItem: { item in
                        if editingMode && item.id == store.selectedInboxId {
                            guardOrPerform(.deleteItem(item))
                        } else {
                            if store.isInspectorOpen(in: .inbox) {
                                store.closeTaskInspector()
                            }
                            store.clearLocalInboxDraft(itemId: item.id)
                            Task { await store.deleteInboxItem(item) }
                        }
                    }
                )
                .frame(
                    minWidth: inspectorOpen ? 210 : 260,
                    idealWidth: listIdealWidth,
                    maxWidth: inspectorOpen ? 260 : 350
                )
                .background(Theme.canvas)

                VitalDivider(style: .pane, axis: .vertical)

                InboxReaderColumnView(
                    store: store,
                    compactBar: compactBar,
                    editingMode: $editingMode,
                    inboxEditorDirty: $inboxEditorDirty,
                    onExitEditing: {
                        guardOrPerform(.exitEditing)
                    },
                    onRequestDiscardEdit: {
                        pendingInboxAction = .exitEditing
                        showDiscardEditAlert = true
                    },
                    onUpdateStatus: { item, nextStatus in
                        if editingMode {
                            guardOrPerform(.updateStatus(item, nextStatus))
                        } else {
                            Task { await store.updateInboxStatus(item, status: nextStatus) }
                        }
                    },
                    onUpdateTags: { item, nextTagIds, requiresGuard in
                        if requiresGuard {
                            guardOrPerform(.updateTags(item, nextTagIds))
                        } else {
                            Task { await store.updateInboxItem(item, fields: ["tagIds": nextTagIds]) }
                        }
                    },
                    onConvertToTask: { item in
                        if editingMode {
                            guardOrPerform(.convertToTask(item))
                        } else {
                            convertingItem = item
                        }
                    },
                    onDeleteItem: { item in
                        if editingMode {
                            guardOrPerform(.deleteItem(item))
                        } else {
                            if store.isInspectorOpen(in: .inbox) {
                                store.closeTaskInspector()
                            }
                            store.clearLocalInboxDraft(itemId: item.id)
                            Task { await store.deleteInboxItem(item) }
                        }
                    },
                    onOpenInboxDeepLink: { targetId in
                        guardOrPerform(.openInboxDeepLink(targetId))
                    },
                    onOpenVitalURL: { routePath in
                        guardOrPerform(.openVitalURL(routePath))
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surface)
            }
        }
        .taskInspectorDrawer(store: store, section: .inbox)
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
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .png, .jpeg, .webP, .gif, .heic, .tiff, .image], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
            return true
        }
        .onAppear {
            restoreDraftIfNeeded(for: store.selectedInboxId)
            syncActiveEditedInboxId()
        }
        .onDisappear {
            store.activeEditedInboxId = nil
        }
        .onChange(of: editingMode) { _, _ in
            syncActiveEditedInboxId()
        }
        .onChange(of: store.selectedInboxId) { _, nextId in
            pendingInboxAction = nil
            if store.isInspectorOpen(in: .inbox) {
                store.closeTaskInspector()
            }
            // Preserve any saved draft on the previous item (e.g. external deep-link / ⌘K switch),
            // and only enter edit mode once the target item's server body has finished loading.
            if let nextId, isBodyReady(for: nextId), selectedItem?.id == nextId, store.loadInboxDraft(itemId: nextId) != nil {
                editingMode = true
                inboxEditorDirty = true
            } else {
                editingMode = false
                inboxEditorDirty = false
            }
            syncActiveEditedInboxId()
        }
        .onChange(of: store.loadingInboxBody) { _, isLoading in
            if !isLoading {
                restoreDraftIfNeeded(for: store.selectedInboxId)
            }
        }
        .onChange(of: store.loadedInboxBodyId) { _, loadedId in
            if loadedId == store.selectedInboxId {
                restoreDraftIfNeeded(for: loadedId)
            }
        }
        .onChange(of: store.selectedInboxDetail?.id) { _, detailId in
            if !store.loadingInboxBody {
                restoreDraftIfNeeded(for: detailId)
            }
        }
        .alert("放弃未保存的修改？", isPresented: $showDiscardEditAlert) {
            Button("继续编辑", role: .cancel) {
                pendingInboxAction = nil
            }
            Button("放弃修改", role: .destructive) {
                let action = pendingInboxAction
                pendingInboxAction = nil
                let currentId = store.selectedInboxId
                let hadRemoteUpdate: Bool
                if let currentId {
                    hadRemoteUpdate = store.inboxRemoteUpdatedIds.remove(currentId) != nil
                    store.clearLocalInboxDraft(itemId: currentId)
                } else {
                    hadRemoteUpdate = false
                }
                inboxEditorDirty = false
                editingMode = false
                syncActiveEditedInboxId()
                if let action {
                    if case .exitEditing = action, hadRemoteUpdate, let currentId {
                        Task { await store.selectInboxItem(currentId) }
                    } else {
                        performPendingAction(action)
                    }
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

    private func isBodyReady(for itemId: String) -> Bool {
        store.loadedInboxBodyId == itemId && !store.loadingInboxBody
    }

    private func syncActiveEditedInboxId() {
        let next = editingMode ? (store.selectedInboxId ?? selectedItem?.id) : nil
        if store.activeEditedInboxId != next {
            store.activeEditedInboxId = next
        }
    }

    private func restoreDraftIfNeeded(for itemId: String?) {
        guard !editingMode,
              let itemId,
              isBodyReady(for: itemId),
              selectedItem?.id == itemId,
              store.loadInboxDraft(itemId: itemId) != nil else {
            return
        }
        editingMode = true
        inboxEditorDirty = true
        syncActiveEditedInboxId()
    }

    private func guardOrPerform(_ action: PendingInboxAction) {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        if editingMode && isCurrentEditorDirty {
            pendingInboxAction = action
            showDiscardEditAlert = true
        } else {
            var reloadCurrentAfterExit: String? = nil
            if editingMode, let currentId = store.selectedInboxId {
                let hadRemoteUpdate = store.inboxRemoteUpdatedIds.remove(currentId) != nil
                store.clearLocalInboxDraft(itemId: currentId)
                if case .exitEditing = action, hadRemoteUpdate {
                    reloadCurrentAfterExit = currentId
                }
            }
            performPendingAction(action)
            if let reloadId = reloadCurrentAfterExit {
                Task { await store.selectInboxItem(reloadId) }
            }
        }
    }

    private func performPendingAction(_ action: PendingInboxAction) {
        inboxEditorDirty = false
        editingMode = false
        syncActiveEditedInboxId()
        switch action {
        case .exitEditing:
            break
        case .switchItem(let targetId):
            Task { await store.selectInboxItem(targetId) }
        case .openInboxDeepLink(let targetId):
            Task { await store.openInboxItemDeepLink(itemId: targetId) }
        case .openVitalURL(let routePath):
            store.openFromNotificationURL(routePath)
        case .changeFilter(let status):
            if store.isInspectorOpen(in: .inbox) {
                store.closeTaskInspector()
            }
            store.inboxFilter = status
            Task { await store.loadInbox(reset: true) }
        case .changeTagFilter(let tagId):
            if store.isInspectorOpen(in: .inbox) {
                store.closeTaskInspector()
            }
            store.inboxTagFilter = tagId
            Task { await store.loadInbox(reset: true) }
        case .updateTags(let item, let nextTagIds):
            Task { await store.updateInboxItem(item, fields: ["tagIds": nextTagIds]) }
        case .updateStatus(let item, let nextStatus):
            Task { await store.updateInboxStatus(item, status: nextStatus) }
        case .convertToTask(let item):
            convertingItem = item
        case .deleteItem(let item):
            if store.isInspectorOpen(in: .inbox) {
                store.closeTaskInspector()
            }
            store.clearLocalInboxDraft(itemId: item.id)
            Task { await store.deleteInboxItem(item) }
        }
    }

    @MainActor
    private final class FileDrop {
        private var remaining: Int
        private var urls: [URL] = []

        init(count: Int) { remaining = count }

        func receive(_ url: URL?) -> [URL]? {
            if let url, url.isFileURL { urls.append(url) }
            remaining -= 1
            return remaining == 0 ? urls : nil
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        // Bind account and destination before starting any asynchronous provider.
        let generation = store.sessionGeneration
        let itemId = selectedItem?.id
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        let batch = FileDrop(count: fileProviders.count)
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                Task { @MainActor in
                    guard generation == store.sessionGeneration,
                          let urls = batch.receive(url), !urls.isEmpty else { return }
                    let media = urls.compactMap { VitalStore.validatedLocalFile(at: $0) }
                    if let itemId, media.count == urls.count,
                       media.allSatisfy({ VitalStore.supportedInboxAssetMimes.contains($0.mime.lowercased()) }) {
                        await store.receiveInboxMedia(media, itemId: itemId, generation: generation)
                    } else {
                        store.handleSystemServiceCapture(text: nil, fileURLs: urls)
                    }
                }
            }
        }

        let supportedRawImageTypes: [(type: UTType, ext: String, mime: String)] = [
            (.gif, "gif", "image/gif"),
            (.webP, "webp", "image/webp"),
            (.heic, "heic", "image/heic"),
            (.png, "png", "image/png"),
            (.jpeg, "jpg", "image/jpeg"),
            (.tiff, "png", "image/png"),
        ]

        for provider in providers where !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            // Browsers can advertise both an image and its web URL.
            if let matched = supportedRawImageTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0.type.identifier) }) {
                provider.loadDataRepresentation(forTypeIdentifier: matched.type.identifier) { data, _ in
                    guard let data, !data.isEmpty, data.count <= 40 * 1024 * 1024 else { return }
                    Task { @MainActor in
                        guard generation == store.sessionGeneration else { return }
                        let bytes: Data
                        if matched.type == .tiff {
                            let png = await Task.detached(priority: .userInitiated) {
                                NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
                            }.value
                            guard let png else { return }
                            bytes = png
                        } else {
                            bytes = data
                        }
                        let filename = "drop-\(UUID().uuidString).\(matched.ext)"
                        let media = InboxMedia(data: bytes, mime: matched.mime, filename: filename)
                        await store.receiveInboxMedia([media], itemId: itemId, generation: generation)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    guard let url, !url.isFileURL else { return }
                    Task { @MainActor in
                        guard generation == store.sessionGeneration else { return }
                        await store.captureInbox(title: "", url: url.absoluteString, markdown: nil)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.utf8PlainText.identifier, options: nil) { item, _ in
                    let str = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                    guard let str else { return }
                    Task { @MainActor in
                        guard generation == store.sessionGeneration else { return }
                        store.handleSystemServiceCapture(text: str, fileURLs: [])
                    }
                }
            }
        }
    }
}

private struct InboxEntityHydrationKey: Equatable {
    let itemId: String
    let online: Bool
    let markdown: String
}

private struct InboxReaderColumnView: View {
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

@MainActor
private final class InboxDateCache {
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

private struct InboxListColumnView: View {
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

private struct InboxRowView: View, Equatable {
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

private struct ConvertInboxSheet: View {
    let item: InboxItem
    let store: VitalStore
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
/// stays in edit mode if PATCH fails, persists local unsaved drafts across window closes/tab switches,
/// and only sends `markdown` when body was actually modified.
private struct InboxEditorPane: View {
    let item: InboxItem
    let initialBody: String
    let store: VitalStore
    @Binding var hasUnsavedChanges: Bool
    let onRequestCancel: () -> Void
    let onOpenInboxEntity: (String) -> Void
    let onOpenVitalURL: (String) -> Void
    let onClose: () -> Void

    @State private var editTitle: String
    @State private var editBody: String
    @State private var restoredFromDraft: Bool
    @State private var draftBaseTitle: String
    @State private var draftBaseBody: String
    @State private var saving: Bool = false
    @State private var isVisible = false
    @State private var editVersion = 0
    private let sessionGeneration: Int

    init(
        item: InboxItem,
        initialBody: String,
        store: VitalStore,
        hasUnsavedChanges: Binding<Bool>,
        onRequestCancel: @escaping () -> Void,
        onOpenInboxEntity: @escaping (String) -> Void,
        onOpenVitalURL: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.item = item
        self.initialBody = initialBody
        self.store = store
        self.sessionGeneration = store.sessionGeneration
        self._hasUnsavedChanges = hasUnsavedChanges
        self.onRequestCancel = onRequestCancel
        self.onOpenInboxEntity = onOpenInboxEntity
        self.onOpenVitalURL = onOpenVitalURL
        self.onClose = onClose
        let existingDraft = store.loadInboxDraft(itemId: item.id)
        self._editTitle = State(initialValue: existingDraft?.title ?? item.title)
        self._editBody = State(initialValue: existingDraft?.body ?? initialBody)
        self._restoredFromDraft = State(initialValue: existingDraft != nil)
        self._draftBaseTitle = State(initialValue: existingDraft?.baseTitle ?? item.title)
        self._draftBaseBody = State(initialValue: existingDraft?.baseBody ?? initialBody)
    }

    private var hasRemoteConflict: Bool {
        (restoredFromDraft && (draftBaseTitle != item.title || draftBaseBody != initialBody))
            || store.inboxRemoteUpdatedIds.contains(item.id)
    }

    private func syncDraftState(title nextTitle: String, body nextBody: String) {
        guard store.sessionGeneration == sessionGeneration else { return }
        editVersion += 1
        // An undo back to the old baseline is still a new edit while saving.
        let isDirty = saving || nextTitle != item.title || nextBody != initialBody
        if hasUnsavedChanges != isDirty { hasUnsavedChanges = isDirty }
        if isDirty {
            store.saveLocalInboxDraft(
                InboxDraft(
                    itemId: item.id,
                    title: nextTitle,
                    body: nextBody,
                    baseTitle: draftBaseTitle,
                    baseBody: draftBaseBody,
                    updatedAt: Date()
                )
            )
        } else {
            restoredFromDraft = false
            store.clearLocalInboxDraft(itemId: item.id)
        }
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { editTitle },
            set: { next in
                guard next != editTitle else { return }
                editTitle = next
                syncDraftState(title: next, body: editBody)
            }
        )
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { editBody },
            set: { next in
                guard next != editBody else { return }
                editBody = next
                syncDraftState(title: editTitle, body: next)
            }
        )
    }

    var body: some View {
        let inspectorOpen = store.isInspectorOpen(in: .inbox)
        let isDirtyNow = hasUnsavedChanges || restoredFromDraft
        VStack(alignment: .leading, spacing: 12) {
            if isDirtyNow {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Theme.warning)
                            .frame(width: 6, height: 6)
                        Text(restoredFromDraft ? "已恢复未保存草稿" : "未保存")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.warning)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Theme.warningSoft, in: Capsule())

                    Spacer()
                }
            }

            if hasRemoteConflict {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.warning)
                    Text("服务端内容已在其他设备更新，保存将覆盖服务端版本，或可放弃草稿加载新版")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Theme.warningSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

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
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    if kind == "task" {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        Task { await store.openTaskInspector(taskId: id, in: .inbox) }
                    } else if kind == "inbox" {
                        onOpenInboxEntity(id)
                    }
                },
                onOpenVitalURL: { routePath in
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    onOpenVitalURL(routePath)
                },
                resolveUploadURL: { attId in
                    await store.resolveUploadURL(attachmentId: attId)
                },
                onUploadAttachment: { data, mime, name in
                    guard store.sessionGeneration == sessionGeneration else { return nil }
                    return await store.uploadEditorAttachment(
                        data: data,
                        mime: mime,
                        filename: name,
                        ownerType: "inbox",
                        ownerId: item.id
                    )
                },
                onUploadError: { store.showToast($0, isError: true) },
                surfaceStyle: .paper
            )
            .id(item.id)
            HStack {
                Spacer()
                Button(isDirtyNow ? "放弃草稿" : "取消") {
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    if editTitle != item.title || editBody != initialBody {
                        hasUnsavedChanges = true
                        onRequestCancel()
                    } else {
                        let hadRemoteUpdate = store.inboxRemoteUpdatedIds.remove(item.id) != nil
                        restoredFromDraft = false
                        hasUnsavedChanges = false
                        store.clearLocalInboxDraft(itemId: item.id)
                        onClose()
                        if hadRemoteUpdate {
                            Task { await store.selectInboxItem(item.id) }
                        }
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
            isVisible = true
            let isDirty = (editTitle != item.title || editBody != initialBody)
            hasUnsavedChanges = isDirty
            if !isDirty && restoredFromDraft {
                restoredFromDraft = false
                store.clearLocalInboxDraft(itemId: item.id)
            }
        }
        .onDisappear {
            isVisible = false
        }
    }

    private func commit() {
        guard store.sessionGeneration == sessionGeneration, store.loadedInboxBodyId == item.id,
              store.selectedInboxId == item.id else { return }
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        let cleanTitle = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !saving else { return }
        let forceOverwriteRemote = store.inboxRemoteUpdatedIds.contains(item.id)
        if !forceOverwriteRemote && cleanTitle == item.title && editBody == initialBody {
            restoredFromDraft = false
            hasUnsavedChanges = false
            store.clearLocalInboxDraft(itemId: item.id)
            store.inboxRemoteUpdatedIds.remove(item.id)
            onClose()
            return
        }
        var fields: [String: Any] = ["title": cleanTitle]
        // Only send `markdown` when the user actually changed the body (or is explicitly overwriting a remote update),
        // preventing accidental body erasure.
        if forceOverwriteRemote || editBody != initialBody {
            fields["markdown"] = editBody
        }
        let sentVersion = editVersion
        let snapshot = store.loadInboxDraft(itemId: item.id) ?? InboxDraft(
            itemId: item.id, title: editTitle, body: editBody,
            baseTitle: draftBaseTitle, baseBody: draftBaseBody, updatedAt: Date()
        )
        saving = true
        Task {
            defer { saving = false }
            guard store.sessionGeneration == sessionGeneration else { return }
            let ok = await store.updateInboxItem(item, fields: fields, submittedDraft: snapshot)
            guard ok, isVisible, store.sessionGeneration == sessionGeneration,
                  store.selectedInboxId == item.id else { return }
            restoredFromDraft = false
            let composing = (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
            guard !composing, sentVersion == editVersion, store.loadInboxDraft(itemId: item.id) == nil else {
                draftBaseTitle = store.selectedInboxDetail?.title ?? cleanTitle
                draftBaseBody = store.selectedInboxMarkdown
                return
            }
            hasUnsavedChanges = false
            store.inboxRemoteUpdatedIds.remove(item.id)
            onClose()
        }
    }
}
