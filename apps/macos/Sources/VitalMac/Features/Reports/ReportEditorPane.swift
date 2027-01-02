import AppKit
import SwiftUI

private struct ReportEntityHydrationKey: Equatable {
    let reportId: String
    let online: Bool
    let markdown: String
}

/// Each session and report uses a separate editor:
/// - Typing never re-renders the 50-row report list or review sidebar
/// - Each report gets a clean `VitalMarkdownEditor` UndoManager so `⌘Z` can never overwrite another report
struct ReportEditorPane<ReviewContent: View>: View {
    let report: VitalReport
    let store: VitalStore
    var compactToolbar: Bool = false
    var inlineReviewAvailable: Bool = true
    @Binding var showReviewSidebar: Bool
    @Binding var showReviewPopover: Bool
    @Binding var pendingInsertToken: (nonce: UUID, token: String)?
    @ViewBuilder var reviewContent: () -> ReviewContent

    @State private var editTitle: String = ""
    @State private var editBody: String = ""
    @State private var baseRevision: Int = 0
    @State private var previewMode: Bool = false
    @State private var saveCoordinator = DocumentSaveCoordinator()
    @State private var pendingCitationInsert: String? = nil

    private var titleBinding: Binding<String> {
        Binding(
            get: { editTitle },
            set: { next in
                guard next != editTitle else { return }
                editTitle = next
                onBodyOrTitleEdited()
            }
        )
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { editBody },
            set: { next in
                guard next != editBody else { return }
                editBody = next
                onBodyOrTitleEdited()
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(report.type.label) · v\(report.revision)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                    Text(VitalDate.displayReportPeriod(start: report.periodStart, end: report.periodEnd))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)

                if saveCoordinator.recoveredDraft {
                    Text("已恢复草稿")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.warning)
                        .lineLimit(1)
                } else if saveCoordinator.saving {
                    Text("保存中…")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                } else if saveCoordinator.dirty {
                    Text("未保存")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if compactToolbar {
                    Menu {
                        Button("填充本期汇总") { runFillSummary() }
                        if report.type == .daily {
                            Button("AI 生成复盘") { runAIGenerate() }
                        }
                    } label: {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 26)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .frame(width: 28, height: 26)
                    .fixedSize()
                    .vitalHover(cornerRadius: 8)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .disabled(saveCoordinator.saving)
                } else {
                    Button("填充汇总") { runFillSummary() }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(saveCoordinator.saving)

                    if report.type == .daily {
                        Button {
                            runAIGenerate()
                        } label: {
                            Label("AI 生成", systemImage: "sparkles")
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(saveCoordinator.saving)
                    }
                }

                Button(previewMode ? "编辑" : "预览") {
                    saveCoordinator.commitActiveIME(resignFirstResponder: true)
                    previewMode.toggle()
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

                let reviewButtonActive = (inlineReviewAvailable && showReviewSidebar) || (!inlineReviewAvailable && showReviewPopover)
                Button {
                    if inlineReviewAvailable {
                        showReviewSidebar.toggle()
                    } else {
                        showReviewPopover.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 12.5, weight: reviewButtonActive ? .semibold : .medium))
                        .foregroundStyle(reviewButtonActive ? Theme.accent : Theme.muted)
                        .frame(width: 30, height: 26)
                        .vitalHover(cornerRadius: 8, active: reviewButtonActive)
                        .background(
                            reviewButtonActive ? Theme.selected : Theme.surfaceSubtle,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("切换本期回顾与引用面板")
                .popover(isPresented: $showReviewPopover, arrowEdge: .bottom) {
                    reviewContent()
                }

                Button {
                    Task { await save(silent: false) }
                } label: {
                    if saveCoordinator.saving {
                        ProgressView().controlSize(.small).tint(Theme.onAccent)
                    } else {
                        Text("保存")
                    }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(store.isInspectorOpen(in: .reports) ? nil : KeyboardShortcut(.return, modifiers: .command))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .help(store.isInspectorOpen(in: .reports) ? "立即保存" : "立即保存 (⌘↩)")
                .disabled(saveCoordinator.saving || editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            if let conflict = store.reportConflict(for: report.id) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                    Text("版本冲突：\(conflict)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.danger)
                        .lineLimit(2)
                    Spacer()
                    Button("复制本机内容") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(editBody, forType: .string)
                        store.showToast("已将本机草稿复制到剪贴板")
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    Button("加载服务端版") {
                        guard !saveCoordinator.saving, !saveCoordinator.isDisappeared else { return }
                        saveCoordinator.commitActiveIME(resignFirstResponder: true)
                        saveCoordinator.cancelAutoSave()
                        saveCoordinator.saving = true
                        Task {
                            defer { if !saveCoordinator.isDisappeared { saveCoordinator.saving = false } }
                            if let fresh = await store.openReport(id: report.id) {
                                guard !saveCoordinator.isDisappeared,
                                      saveCoordinator.isSessionValid(store.sessionGeneration),
                                      fresh.id == report.id else { return }
                                store.clearReportDraft(reportId: fresh.id)
                                store.setReportConflict(nil, for: fresh.id)
                                loadReport(fresh)
                            }
                        }
                    }
                    .buttonStyle(VitalDangerButtonStyle(compact: true))
                    .disabled(saveCoordinator.saving)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Theme.dangerSoft)
            }

            VStack(alignment: .leading, spacing: 12) {
                TextField("复盘标题", text: titleBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)

                if previewMode {
                    ScrollView {
                        MarkdownDocumentView(
                            markdown: editBody,
                            fontSize: 14.5,
                            embeds: report.embeds,
                            resolveEntity: { kind, id in
                                resolvePreviewEntity(kind: kind, id: id)
                            },
                            resolveUploadURL: { attId in
                                await store.resolveUploadURL(attachmentId: attId)
                            },
                            onOpenEntity: { kind, id in
                                if kind == "task" {
                                    saveCoordinator.commitActiveIME(resignFirstResponder: true)
                                    Task { await store.openTaskInspector(taskId: id, in: .reports) }
                                } else if kind == "inbox" {
                                    saveCoordinator.commitActiveIME()
                                    store.openFromNotificationURL("/inbox/\(id)")
                                }
                            },
                            onOpenVitalURL: { routePath in
                                store.openFromNotificationURL(routePath)
                            }
                        )
                        .padding(.vertical, 6)
                        .task(id: ReportEntityHydrationKey(reportId: report.id, online: store.online, markdown: editBody)) {
                            let entities = VitalWikiLinkResolver.extractEntities(from: editBody)
                            if !entities.isEmpty {
                                store.hydrateEntityTitles(for: entities.map { (kind: $0.kind, id: $0.id) })
                            }
                        }
                    }
                } else {
                    VitalMarkdownEditor(
                        text: bodyBinding,
                        documentId: "report:\(report.id)",
                        defaultLiveMarkdown: store.liveMarkdownEditorEnabled,
                        isOnline: store.online,
                        fontSize: 14,
                        placeholder: "写下本期的完成情况、反思与下阶段计划…（停输自动保存，或从右侧插入任务/收集引用）",
                        isEditable: true,
                        fitsContent: false,
                        minHeight: 260,
                        showToolbar: true,
                        showSourceToggle: true,
                        pendingInsertText: $pendingCitationInsert,
                        pendingInsertAppendIfUntouched: true,
                        stealFocusOnPendingInsert: false,
                        onOpenEntity: { kind, id in
                            saveCoordinator.commitActiveIME()
                            if kind == "task" {
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                Task { await store.openTaskInspector(taskId: id, in: .reports) }
                            } else if kind == "inbox" {
                                store.openFromNotificationURL("/inbox/\(id)")
                            }
                        },
                        onOpenVitalURL: { routePath in
                            saveCoordinator.commitActiveIME()
                            store.openFromNotificationURL(routePath)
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
                                ownerType: "report",
                                ownerId: report.id
                            )
                        },
                        onUploadError: { store.showToast($0, isError: true) },
                        surfaceStyle: .paper
                    )
                    .id(report.id)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            saveCoordinator.markAppeared(sessionGeneration: store.sessionGeneration)
            loadReport(report)
        }
        .onChange(of: report.revision) { _, newRev in
            guard !saveCoordinator.isHydrating, !saveCoordinator.saving, newRev != baseRevision else { return }
            if let savedAt = saveCoordinator.lastDraftSavedAt,
               store.reportLastFlushedSavedAt[report.id] == savedAt {
                baseRevision = newRev
                saveCoordinator.markClean()
                return
            }
            if !saveCoordinator.dirty {
                loadReport(report)
            } else {
                store.setReportConflict("复盘已在其他设备修改（最新 v\(newRev)），可复制本机内容或加载服务端版", for: report.id)
            }
        }
        .onChange(of: store.online) { _, isOnline in
            if isOnline && saveCoordinator.dirty && !saveCoordinator.saving && store.reportConflict(for: report.id) == nil {
                scheduleAutoSave(delayNs: 600_000_000)
            }
        }
        .onChange(of: inlineReviewAvailable) { _, available in
            if available && showReviewPopover {
                showReviewPopover = false
            }
        }
        .onChange(of: pendingInsertToken?.nonce) { _, _ in
            guard let req = pendingInsertToken else { return }
            pendingInsertToken = nil
            insertToken(req.token)
        }
        .onDisappear {
            saveCoordinator.markDisappeared()
            guard store.isAuthenticated, saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
            let hasEdits = saveCoordinator.dirty || (baseRevision == report.revision && (editTitle != report.title || editBody != report.bodyMd))
            if hasEdits {
                if !saveCoordinator.saving && store.reportConflict(for: report.id) == nil {
                    let savedAt = persistLocalDraft(immediate: true)
                    let cleanTitle = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanTitle.isEmpty {
                        store.flushDetachedReportEdit(
                            reportId: report.id,
                            periodType: report.type.rawValue,
                            periodKey: report.periodStart,
                            content: editBody,
                            baseUpdatedAt: report.updatedAt,
                            title: cleanTitle,
                            baseRevision: baseRevision,
                            draftSavedAt: savedAt
                        )
                    }
                } else if saveCoordinator.saving,
                          let existing = store.latestReportDraft(reportId: report.id),
                          existing.savedAt == saveCoordinator.lastDraftSavedAt {
                    // Flush existing draft to disk without changing `savedAt` so in-flight `save` can match & clear cleanly.
                    store.saveReportDraft(
                        reportId: report.id,
                        title: existing.title,
                        bodyMd: existing.bodyMd,
                        baseRevision: existing.baseRevision,
                        immediate: true,
                        savedAt: existing.savedAt
                    )
                } else {
                    persistLocalDraft(immediate: true)
                }
            }
        }
    }

    private func resolvePreviewEntity(kind: String, id: String) -> (title: String, isDone: Bool)? {
        if let review = store.selectedReportReview, review.reportId == report.id {
            if kind == "task" {
                if let t = review.completed.first(where: { $0.completionId != nil && $0.taskId == id }) {
                    return (t.title, t.status == .done)
                }
                if let t = review.carried.first(where: { $0.taskId == id }) {
                    return (t.title, t.status == .done)
                }
            } else if kind == "inbox" {
                if let i = review.captured.first(where: { $0.inboxId == id }) {
                    return (i.title, false)
                }
            }
        }
        return store.resolvedEntityChip(kind: kind, id: id)
    }

    private func insertToken(_ token: String) {
        if editBody.contains(token) {
            store.showToast("正文中已包含该引用")
            return
        }
        if !previewMode {
            pendingCitationInsert = token + "\n"
            store.showToast("已插入引用到复盘正文")
            return
        }
        if editBody.isEmpty {
            editBody = token + "\n"
        } else if editBody.hasSuffix("\n") {
            editBody += token + "\n"
        } else {
            editBody += "\n" + token + "\n"
        }
        onBodyOrTitleEdited()
        store.showToast("已插入引用到复盘正文")
    }

    @discardableResult
    private func persistLocalDraft(immediate: Bool) -> Date {
        let now = Date()
        saveCoordinator.lastDraftSavedAt = now
        store.saveReportDraft(
            reportId: report.id,
            title: editTitle,
            bodyMd: editBody,
            baseRevision: baseRevision,
            immediate: immediate,
            savedAt: now
        )
        return now
    }

    private func loadReport(_ src: VitalReport) {
        saveCoordinator.resetPendingSave()
        saveCoordinator.performHydration {
            if let draft = store.latestReportDraft(reportId: src.id) {
                baseRevision = draft.baseRevision
                saveCoordinator.lastDraftSavedAt = draft.savedAt
                editTitle = draft.title
                editBody = draft.bodyMd
                saveCoordinator.recoveredDraft = true
                saveCoordinator.dirty = true
            } else {
                baseRevision = src.revision
                saveCoordinator.lastDraftSavedAt = nil
                editTitle = src.title
                editBody = src.bodyMd
                saveCoordinator.recoveredDraft = false
                saveCoordinator.dirty = false
            }
        }
    }

    private func runFillSummary() {
        saveCoordinator.commitActiveIME(resignFirstResponder: true)
        Task {
            guard saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
            saveCoordinator.cancelAutoSave()
            let sentVersion = saveCoordinator.editVersion
            let hasDirtyEdits = saveCoordinator.dirty || editTitle != report.title || editBody != report.bodyMd
            saveCoordinator.saving = true
            defer { if !saveCoordinator.isDisappeared { saveCoordinator.saving = false } }
            let (updated, didFill) = await store.fillCurrentReport(
                report,
                dirtyTitle: hasDirtyEdits ? editTitle : nil,
                dirtyBody: hasDirtyEdits ? editBody : nil,
                baseRevision: baseRevision
            )
            guard !saveCoordinator.isDisappeared, saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
            if didFill, let updated {
                loadReport(updated)
            } else if let preSaved = updated {
                baseRevision = preSaved.revision
                if saveCoordinator.editVersion == sentVersion && store.reportConflict(for: report.id) == nil {
                    saveCoordinator.markClean()
                    store.clearReportDraft(reportId: report.id)
                } else if saveCoordinator.dirty {
                    persistLocalDraft(immediate: false)
                }
            }
        }
    }

    private func runAIGenerate() {
        saveCoordinator.commitActiveIME(resignFirstResponder: true)
        Task {
            guard saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
            saveCoordinator.cancelAutoSave()
            let sentVersion = saveCoordinator.editVersion
            let hasDirtyEdits = saveCoordinator.dirty || editTitle != report.title || editBody != report.bodyMd
            saveCoordinator.saving = true
            defer { if !saveCoordinator.isDisappeared { saveCoordinator.saving = false } }
            if let updated = await store.generateCurrentReportAI(
                report,
                dirtyTitle: hasDirtyEdits ? editTitle : nil,
                dirtyBody: hasDirtyEdits ? editBody : nil,
                baseRevision: baseRevision
            ) {
                guard !saveCoordinator.isDisappeared, saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
                baseRevision = updated.revision
                // Reset dirty/recoveredDraft after pre-save so the async AI worker's WS revision push
                // loads cleanly instead of triggering a false 409 conflict banner!
                if saveCoordinator.editVersion == sentVersion && store.reportConflict(for: report.id) == nil {
                    saveCoordinator.markClean()
                    store.clearReportDraft(reportId: report.id)
                }
            }
        }
    }

    private func onBodyOrTitleEdited() {
        guard !saveCoordinator.isHydrating, saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
        saveCoordinator.markEdited()
        if !saveCoordinator.saving && editTitle == report.title && editBody == report.bodyMd {
            saveCoordinator.cancelAutoSave()
            saveCoordinator.markClean()
            store.clearReportDraft(reportId: report.id)
            return
        }
        saveCoordinator.dirty = true
        persistLocalDraft(immediate: false)
        scheduleAutoSave()
    }

    private func scheduleAutoSave(delayNs: UInt64 = 2_000_000_000) {
        saveCoordinator.scheduleAutoSave(after: delayNs) {
            guard saveCoordinator.isSessionValid(store.sessionGeneration),
                  !saveCoordinator.isDisappeared,
                  saveCoordinator.dirty,
                  !saveCoordinator.saving,
                  store.reportConflict(for: report.id) == nil,
                  !editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            await save(silent: true)
        }
    }

    private func save(silent: Bool) async {
        guard saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
        if !silent {
            saveCoordinator.commitActiveIME(resignFirstResponder: true)
        }
        if saveCoordinator.saving {
            saveCoordinator.coalescePendingSave(silent: silent)
            return
        }
        let cleanTitle = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            if !silent { store.showToast("复盘标题不能为空", isError: true) }
            return
        }
        let hasChanges = saveCoordinator.dirty || saveCoordinator.recoveredDraft || cleanTitle != report.title || editBody != report.bodyMd
        if !hasChanges {
            if !silent { store.showToast("已是最新，无需保存") }
            return
        }
        saveCoordinator.cancelAutoSave()
        let sentVersion = saveCoordinator.editVersion
        let savedAtBefore = saveCoordinator.lastDraftSavedAt
        saveCoordinator.saving = true
        let saved = await store.saveReport(
            report,
            title: cleanTitle,
            bodyMd: editBody,
            baseRevision: baseRevision,
            silentToast: silent,
            clearDraft: false
        )
        guard saveCoordinator.isSessionValid(store.sessionGeneration) else { return }

        if saveCoordinator.isDisappeared {
            if let saved {
                if saveCoordinator.isSaveCurrent(sentVersion: sentVersion) {
                    if savedAtBefore == nil || store.latestReportDraft(reportId: report.id)?.savedAt == savedAtBefore {
                        store.clearReportDraft(reportId: report.id)
                    }
                } else if (saveCoordinator.lastDraftSavedAt == nil || store.latestReportDraft(reportId: report.id)?.savedAt == saveCoordinator.lastDraftSavedAt),
                          store.reportConflict(for: report.id) == nil {
                    let latestTitle = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !latestTitle.isEmpty {
                        let now = Date()
                        store.saveReportDraft(
                            reportId: report.id,
                            title: latestTitle,
                            bodyMd: editBody,
                            baseRevision: saved.revision,
                            immediate: true,
                            savedAt: now
                        )
                        store.flushDetachedReportEdit(
                            reportId: report.id,
                            periodType: report.type.rawValue,
                            periodKey: report.periodStart,
                            content: editBody,
                            baseUpdatedAt: saved.updatedAt,
                            title: latestTitle,
                            baseRevision: saved.revision,
                            draftSavedAt: now
                        )
                    }
                }
            }
            return
        }

        saveCoordinator.saving = false

        if let saved {
            baseRevision = saved.revision
            if saveCoordinator.isSaveCurrent(sentVersion: sentVersion) {
                // Do NOT call `loadReport` on self-save — avoids `isHydrating` swallowing fast subsequent keystrokes.
                saveCoordinator.markClean()
                if savedAtBefore == nil || store.latestReportDraft(reportId: report.id)?.savedAt == savedAtBefore {
                    store.clearReportDraft(reportId: report.id)
                }
            } else {
                let pending = saveCoordinator.takePendingSave()
                persistLocalDraft(immediate: false)
                if let pending, store.reportConflict(for: report.id) == nil {
                    await save(silent: pending.silent)
                } else {
                    scheduleAutoSave(delayNs: 1_000_000_000)
                }
            }
        } else {
            saveCoordinator.resetPendingSave()
        }
    }
}
