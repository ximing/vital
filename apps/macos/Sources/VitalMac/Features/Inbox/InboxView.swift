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
        DocumentSaveCoordinator.commitActiveIME(resignFirstResponder: true)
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
