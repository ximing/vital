import AppKit
import SwiftUI

/// Isolated inbox article editor so typing never re-renders the sidebar list,
/// stays in edit mode if PATCH fails, persists local unsaved drafts across window closes/tab switches,
/// and only sends `markdown` when body was actually modified.
struct InboxEditorPane: View {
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
    @State private var draftBaseTitle: String
    @State private var draftBaseBody: String
    @State private var saveCoordinator: DocumentSaveCoordinator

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
        self._hasUnsavedChanges = hasUnsavedChanges
        self.onRequestCancel = onRequestCancel
        self.onOpenInboxEntity = onOpenInboxEntity
        self.onOpenVitalURL = onOpenVitalURL
        self.onClose = onClose
        let existingDraft = store.loadInboxDraft(itemId: item.id)
        self._editTitle = State(initialValue: existingDraft?.title ?? item.title)
        self._editBody = State(initialValue: existingDraft?.body ?? initialBody)
        self._draftBaseTitle = State(initialValue: existingDraft?.baseTitle ?? item.title)
        self._draftBaseBody = State(initialValue: existingDraft?.baseBody ?? initialBody)
        self._saveCoordinator = State(initialValue: DocumentSaveCoordinator(
            sessionGeneration: store.sessionGeneration,
            isHydrating: false,
            recoveredDraft: existingDraft != nil
        ))
    }

    private var hasRemoteConflict: Bool {
        (saveCoordinator.recoveredDraft && (draftBaseTitle != item.title || draftBaseBody != initialBody))
            || store.inboxRemoteUpdatedIds.contains(item.id)
    }

    private func syncDraftState(title nextTitle: String, body nextBody: String) {
        guard saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
        saveCoordinator.markEdited()
        // An undo back to the old baseline is still a new edit while saving.
        let isDirty = saveCoordinator.saving || nextTitle != item.title || nextBody != initialBody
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
            saveCoordinator.recoveredDraft = false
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
        let isDirtyNow = hasUnsavedChanges || saveCoordinator.recoveredDraft
        VStack(alignment: .leading, spacing: 12) {
            if isDirtyNow {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Theme.warning)
                            .frame(width: 6, height: 6)
                        Text(saveCoordinator.recoveredDraft ? "已恢复未保存草稿" : "未保存")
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
                    saveCoordinator.commitActiveIME()
                    if kind == "task" {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        Task { await store.openTaskInspector(taskId: id, in: .inbox) }
                    } else if kind == "inbox" {
                        onOpenInboxEntity(id)
                    }
                },
                onOpenVitalURL: { routePath in
                    saveCoordinator.commitActiveIME()
                    onOpenVitalURL(routePath)
                },
                resolveUploadURL: { attId in
                    await store.resolveUploadURL(attachmentId: attId)
                },
                onUploadAttachment: { data, mime, name in
                    guard saveCoordinator.isSessionValid(store.sessionGeneration) else { return nil }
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
                    saveCoordinator.commitActiveIME(resignFirstResponder: true)
                    if editTitle != item.title || editBody != initialBody {
                        hasUnsavedChanges = true
                        onRequestCancel()
                    } else {
                        let hadRemoteUpdate = store.inboxRemoteUpdatedIds.remove(item.id) != nil
                        saveCoordinator.recoveredDraft = false
                        hasUnsavedChanges = false
                        store.clearLocalInboxDraft(itemId: item.id)
                        onClose()
                        if hadRemoteUpdate {
                            Task { await store.selectInboxItem(item.id) }
                        }
                    }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(saveCoordinator.saving)
                Button {
                    commit()
                } label: {
                    if saveCoordinator.saving { ProgressView().controlSize(.small).tint(Theme.onAccent) }
                    else { Text(inspectorOpen ? "保存修改" : "保存修改 (⌘↵)") }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(inspectorOpen ? nil : KeyboardShortcut(.return, modifiers: .command))
                .disabled(saveCoordinator.saving || editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            saveCoordinator.markVisible()
            let isDirty = (editTitle != item.title || editBody != initialBody)
            hasUnsavedChanges = isDirty
            if !isDirty && saveCoordinator.recoveredDraft {
                saveCoordinator.recoveredDraft = false
                store.clearLocalInboxDraft(itemId: item.id)
            }
        }
        .onDisappear {
            saveCoordinator.markDisappeared()
        }
    }

    private func commit() {
        guard saveCoordinator.isSessionValid(store.sessionGeneration),
              store.loadedInboxBodyId == item.id,
              store.selectedInboxId == item.id else { return }
        saveCoordinator.commitActiveIME(resignFirstResponder: true)
        let cleanTitle = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !saveCoordinator.saving else { return }
        let forceOverwriteRemote = store.inboxRemoteUpdatedIds.contains(item.id)
        if !forceOverwriteRemote && cleanTitle == item.title && editBody == initialBody {
            saveCoordinator.recoveredDraft = false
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
        let sentVersion = saveCoordinator.editVersion
        let snapshot = store.loadInboxDraft(itemId: item.id) ?? InboxDraft(
            itemId: item.id, title: editTitle, body: editBody,
            baseTitle: draftBaseTitle, baseBody: draftBaseBody, updatedAt: Date()
        )
        saveCoordinator.saving = true
        Task {
            defer { saveCoordinator.saving = false }
            guard saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
            let ok = await store.updateInboxItem(item, fields: fields, submittedDraft: snapshot)
            guard ok, !saveCoordinator.isDisappeared,
                  saveCoordinator.isSessionValid(store.sessionGeneration),
                  store.selectedInboxId == item.id else { return }
            saveCoordinator.recoveredDraft = false
            let composing = (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
            guard !composing, sentVersion == saveCoordinator.editVersion, store.loadInboxDraft(itemId: item.id) == nil else {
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
