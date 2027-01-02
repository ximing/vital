import AppKit
import SwiftUI

struct TaskDetailEditor: View {
    let task: VitalTask
    let store: VitalStore
    var isDrawer: Bool = false
    var onSelectTask: ((String) -> Void)? = nil
    var onOpenInTodos: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var form = TaskDetailFormState()
    @State private var syncedForm = TaskDetailFormState()
    @State private var baseUpdatedAt: String = ""
    @State private var saveCoordinator = DocumentSaveCoordinator()
    @State private var proposalsController = TaskAgentProposalsController()
    @State private var showMoreProperties: Bool = false
    @State private var notesRawSourceOverride: Bool? = nil

    private var isCalendarMirror: Bool { task.calendarKey != nil }
    private var isHabitInstance: Bool { task.habitId != nil }

    private var currentServerTask: VitalTask {
        store.cachedTask(id: task.id) ?? task
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { form.title },
            set: { next in
                let cleaned: String
                if next.contains("\n") {
                    cleaned = next
                        .trimmingCharacters(in: .newlines)
                        .replacingOccurrences(of: "\r\n", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                } else {
                    cleaned = next
                }
                guard cleaned != form.title else { return }
                form.title = cleaned
                onFieldEdited()
            }
        )
    }

    private var notesBinding: Binding<String> {
        Binding(
            get: { form.notes },
            set: { next in
                guard next != form.notes else { return }
                form.notes = next
                onFieldEdited()
            }
        )
    }

    private var scheduleBinding: Binding<TaskScheduleState> {
        Binding(
            get: {
                form.scheduleState(hasCustomRecurrence: task.recurrence != nil && task.recurrenceKind == nil)
            },
            set: { next in
                form.applyScheduleState(next)
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            TaskDetailToolbar(
                task: task,
                store: store,
                form: $form,
                scheduleBinding: scheduleBinding,
                saveCoordinator: saveCoordinator,
                isCalendarMirror: isCalendarMirror,
                isHabitInstance: isHabitInstance,
                onSelectTask: onSelectTask,
                onOpenInTodos: onOpenInTodos,
                onClose: onClose,
                onFieldEdited: { onFieldEdited() },
                onToggleCompletion: { Task { await toggleCompletionFromEditor() } },
                onSaveExplicit: { Task { await saveChanges(enforceVersion: true, silent: false) } },
                onForceOverrideSave: { Task { await saveChanges(enforceVersion: false, silent: false) } },
                onReloadLatest: { reloadLatestFromConflict() },
                onQuickReschedule: { offset in
                    if form.quickReschedule(dayOffset: offset, timeZone: store.userTimeZone) {
                        onFieldEdited()
                    }
                }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    heroTitleSection

                    TaskMetadataBadgesView(
                        task: task,
                        store: store,
                        form: $form,
                        showMoreProperties: $showMoreProperties,
                        isCalendarMirror: isCalendarMirror,
                        isHabitInstance: isHabitInstance,
                        onFieldEdited: { onFieldEdited() }
                    )

                    TaskAgentProposalsCard(
                        task: task,
                        delegable: form.delegable,
                        status: form.status,
                        saving: saveCoordinator.saving,
                        controller: proposalsController,
                        onRefresh: { Task { await refreshAgentProposals() } },
                        onTriggerDraft: { Task { await triggerDraftProposal() } },
                        onSettle: { action, feedback in Task { await settleProposal(action, feedback: feedback) } }
                    )

                    notesEditorSection

                    if task.parentId == nil && !isHabitInstance {
                        TaskSubtasksSection(
                            task: task,
                            store: store,
                            isCalendarMirror: isCalendarMirror,
                            onSelectTask: onSelectTask
                        )
                    }

                    TaskMorePropertiesSection(
                        task: task,
                        store: store,
                        form: $form,
                        showMoreProperties: $showMoreProperties,
                        saveCoordinator: saveCoordinator,
                        isCalendarMirror: isCalendarMirror,
                        isHabitInstance: isHabitInstance,
                        onDelegableDisabled: { proposalsController.reset() },
                        onFieldEdited: { onFieldEdited() }
                    )
                }
                .padding(.horizontal, 18)
                .padding(.top, task.parentId == nil ? 14 : 8)
                .padding(.bottom, 24)
            }
        }
        .onAppear {
            saveCoordinator.markAppeared(sessionGeneration: store.sessionGeneration)
            loadFrom(task)
        }
        .task(id: task.id) {
            await store.loadSubtasksForParent(task, force: isDrawer, intoTodayInspector: isDrawer)
            await refreshAgentProposals()
        }
        .onChange(of: task.delegable) { _, next in
            if next == true {
                if !proposalsController.aiActionBusy && !saveCoordinator.isDisappeared {
                    Task { await refreshAgentProposals() }
                }
            } else {
                proposalsController.reset()
            }
        }
        .onChange(of: task.status) { oldStatus, next in
            if next == .done || next == .canceled {
                proposalsController.reset()
            } else if (oldStatus == .done || oldStatus == .canceled) && (next == .todo || next == .doing) {
                if !proposalsController.aiActionBusy && !saveCoordinator.isDisappeared {
                    Task { await refreshAgentProposals() }
                }
            }
        }
        .onChange(of: task.updatedAt) { _, newUpdatedAt in
            handleTaskUpdatedAtChange(newUpdatedAt)
        }
        .onChange(of: store.externalTaskPatches[task.id]) { _, notice in
            handleExternalPatchNotice(notice)
        }
        .onChange(of: store.online) { _, isOnline in
            if isOnline && saveCoordinator.dirty && !saveCoordinator.saving && store.taskConflict(for: task.id) == nil {
                scheduleAutoSave(delayNs: 600_000_000)
            }
        }
        .onDisappear {
            handleDisappear()
        }
    }

    @ViewBuilder
    private var heroTitleSection: some View {
        if isCalendarMirror {
            VStack(alignment: .leading, spacing: 5) {
                Text(form.title.isEmpty ? task.title : form.title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(task.status == .done ? Theme.muted : Theme.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                    Text("标题与时间由系统日历同步；可编辑备注、状态、标签与线程")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(Theme.tertiary)
            }
        } else {
            TextField("任务标题", text: titleBinding, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(task.status == .done ? Theme.muted : Theme.ink)
                .lineLimit(1...4)
        }
    }

    private var notesEditorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            let notesRawMode = notesRawSourceOverride ?? !store.liveMarkdownEditorEnabled
            HStack(spacing: 8) {
                Text("备注")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                Spacer()
                HStack(spacing: 2) {
                    Button {
                        saveCoordinator.commitActiveIME(resignFirstResponder: true)
                        notesRawSourceOverride = false
                    } label: {
                        Text("实时")
                            .font(.system(size: 11, weight: !notesRawMode ? .semibold : .medium))
                            .foregroundStyle(!notesRawMode ? Theme.accent : Theme.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .vitalHover(cornerRadius: 6, active: !notesRawMode)
                    }
                    .buttonStyle(.plain)
                    .help("切换模式会清空当前文档撤销记录")

                    Button {
                        saveCoordinator.commitActiveIME(resignFirstResponder: true)
                        notesRawSourceOverride = true
                    } label: {
                        Text("源码")
                            .font(.system(size: 11, weight: notesRawMode ? .semibold : .medium))
                            .foregroundStyle(notesRawMode ? Theme.accent : Theme.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .vitalHover(cornerRadius: 6, active: notesRawMode)
                    }
                    .buttonStyle(.plain)
                    .help("切换模式会清空当前文档撤销记录")
                }
                .padding(2)
                .vitalSubtleSurface(cornerRadius: 7)
            }

            VitalMarkdownEditor(
                text: notesBinding,
                documentId: "task:\(task.id)",
                defaultLiveMarkdown: store.liveMarkdownEditorEnabled,
                isOnline: store.online,
                fontSize: 14,
                placeholder: "补充背景、步骤或参考链接…",
                isEditable: true,
                fitsContent: true,
                minHeight: 200,
                showToolbar: true,
                showSourceToggle: false,
                externalRawSourceMode: Binding(
                    get: { notesRawSourceOverride ?? !store.liveMarkdownEditorEnabled },
                    set: { notesRawSourceOverride = $0 }
                ),
                onOpenEntity: { kind, id in
                    saveCoordinator.commitActiveIME()
                    openLinkedEntity(kind: kind, id: id)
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
                        ownerType: "task",
                        ownerId: task.id
                    )
                },
                onUploadError: { store.showToast($0, isError: true) }
            )

            TaskLinkedEntitiesChipsView(
                notes: form.notes,
                store: store,
                onOpenEntity: { kind, id in
                    openLinkedEntity(kind: kind, id: id)
                }
            )
        }
    }

    // MARK: - Lifecycle & Patch Handling

    private func handleTaskUpdatedAtChange(_ newUpdatedAt: String) {
        if let notice = store.externalTaskPatches[task.id],
           notice.updatedAt == newUpdatedAt,
           (baseUpdatedAt == notice.previousUpdatedAt || baseUpdatedAt == newUpdatedAt) {
            return
        }
        guard !saveCoordinator.isHydrating, !saveCoordinator.saving, newUpdatedAt != baseUpdatedAt else { return }
        if !saveCoordinator.dirty {
            loadFrom(task)
        } else {
            store.setTaskConflict("任务已在其他设备更新，可拉取最新或覆盖保存", for: task.id)
        }
    }

    private func handleExternalPatchNotice(_ notice: VitalStore.ExternalTaskPatchNotice?) {
        guard let notice else { return }
        let noticeNonce = notice.nonce
        let latest = currentServerTask
        let contiguous = (baseUpdatedAt == notice.previousUpdatedAt || baseUpdatedAt == notice.updatedAt)
        if !saveCoordinator.dirty && !contiguous {
            loadFrom(latest)
            DispatchQueue.main.async { [store, taskId = task.id, noticeNonce] in
                store.consumeExternalTaskPatch(taskId: taskId, nonce: noticeNonce)
            }
            return
        }
        saveCoordinator.performHydration({
            var clearedDirty = false
            if contiguous {
                baseUpdatedAt = notice.updatedAt
                if let clearedAt = notice.clearsDirtyIfMatchesSavedAt,
                   saveCoordinator.lastDraftSavedAt == clearedAt || store.taskDrafts[task.id] == nil {
                    saveCoordinator.dirty = false
                    saveCoordinator.recoveredDraft = false
                    if saveCoordinator.lastDraftSavedAt == clearedAt {
                        saveCoordinator.lastDraftSavedAt = nil
                    }
                    clearedDirty = true
                }
            } else if saveCoordinator.dirty && store.taskConflict(for: task.id) == nil {
                store.setTaskConflict("任务已在其他设备更新，可拉取最新或覆盖保存", for: task.id)
            }
            form.applyExternalPatch(from: latest, changedFields: notice.changedFields)
            if clearedDirty || !saveCoordinator.dirty {
                syncedForm = form
            } else {
                syncedForm.applyExternalPatch(from: latest, changedFields: notice.changedFields)
            }
        }, onAlwaysFinish: { [store, taskId = task.id, noticeNonce] in
            store.consumeExternalTaskPatch(taskId: taskId, nonce: noticeNonce)
        })
    }

    private func handleDisappear() {
        saveCoordinator.markDisappeared()
        proposalsController.cancelPolling()
        guard store.isAuthenticated, saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
        let baseline = currentServerTask
        let fields = buildDiffFields()
        let hasManagedDirty = saveCoordinator.dirty && store.taskDrafts[task.id] != nil
        let hasUnmarkedDiff = !saveCoordinator.dirty && !baseUpdatedAt.isEmpty && baseline.updatedAt == baseUpdatedAt && !fields.isEmpty
        guard hasManagedDirty || hasUnmarkedDiff else { return }

        var rebasedExpectedAt: String? = nil
        var rebasedNotice: VitalStore.ExternalTaskPatchNotice? = nil
        var effectiveForm = form
        var fieldsToFlush = fields
        if let notice = store.externalTaskPatches[task.id],
           notice.updatedAt != baseUpdatedAt {
            if let rebased = Self.rebaseExternalPatch(
                form: form,
                syncedForm: syncedForm,
                baseline: baseline,
                baseUpdatedAt: baseUpdatedAt,
                notice: notice,
                timeZone: store.userTimeZone
            ) {
                rebasedExpectedAt = notice.updatedAt
                rebasedNotice = notice
                effectiveForm = rebased.rebasedForm
                fieldsToFlush = rebased.fieldsToFlush
            } else {
                return
            }
        }
        if !saveCoordinator.saving && store.taskConflict(for: task.id) == nil {
            let expectedAt = rebasedExpectedAt ?? (baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt)
            var snapshot = effectiveForm.draftSnapshot(
                baseline: baseline,
                baseUpdatedAt: expectedAt,
                timeZone: store.userTimeZone
            )
            if let notice = rebasedNotice,
               let existing = store.latestTaskDraft(taskId: task.id),
               existing.baseUpdatedAt == notice.updatedAt {
                applyExternalFields(from: existing, changedFields: notice.changedFields, to: &snapshot)
            }
            saveCoordinator.lastDraftSavedAt = snapshot.savedAt
            store.saveTaskDraft(snapshot, immediate: true)
            let cleanTitle = effectiveForm.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTitle.isEmpty && !fieldsToFlush.isEmpty {
                store.flushDetachedTaskEdit(
                    taskId: baseline.id,
                    baseline: baseline,
                    fields: fieldsToFlush,
                    expectedUpdatedAt: expectedAt,
                    snapshotSavedAt: snapshot.savedAt
                )
            }
        } else if saveCoordinator.saving,
                  let existing = store.latestTaskDraft(taskId: task.id),
                  existing.savedAt == saveCoordinator.lastDraftSavedAt {
            // Flush existing draft to disk without changing `savedAt` so in-flight `saveChanges` can match & clear cleanly.
            store.saveTaskDraft(existing, immediate: true)
        } else {
            let expectedAt = rebasedExpectedAt ?? (baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt)
            var snapshot = effectiveForm.draftSnapshot(
                baseline: baseline,
                baseUpdatedAt: expectedAt,
                timeZone: store.userTimeZone
            )
            if let notice = rebasedNotice,
               let existing = store.latestTaskDraft(taskId: task.id),
               existing.baseUpdatedAt == notice.updatedAt {
                applyExternalFields(from: existing, changedFields: notice.changedFields, to: &snapshot)
            }
            saveCoordinator.lastDraftSavedAt = snapshot.savedAt
            store.saveTaskDraft(snapshot, immediate: true)
        }
    }

    // MARK: - AI Proposals

    private func refreshAgentProposals() async {
        await proposalsController.refresh(
            task: task,
            store: store,
            saveCoordinator: saveCoordinator
        )
    }

    private func triggerDraftProposal() async {
        await proposalsController.triggerDraft(
            task: task,
            store: store,
            saveCoordinator: saveCoordinator,
            isDelegable: { form.delegable },
            saveBeforeAction: { await saveChanges(enforceVersion: true, silent: true, showErrorToast: true) }
        )
    }

    private func settleProposal(_ action: AgentAction, feedback: String) async {
        await proposalsController.settle(
            action,
            feedback: feedback,
            task: task,
            store: store,
            saveCoordinator: saveCoordinator,
            saveBeforeAction: { await saveChanges(enforceVersion: true, silent: true, showErrorToast: true) },
            onAcceptedFreshTask: { fresh in loadFrom(fresh) }
        )
    }

    // MARK: - Draft & Save

    private func currentDraftSnapshot(baseUpdatedAtOverride: String? = nil) -> TaskDraft {
        let baseline = currentServerTask
        return form.draftSnapshot(
            baseline: baseline,
            baseUpdatedAt: baseUpdatedAtOverride ?? (baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt),
            timeZone: store.userTimeZone
        )
    }

    private func loadFrom(_ source: VitalTask) {
        saveCoordinator.resetPendingSave()
        let existingPatchNonce = store.externalTaskPatches[source.id]?.nonce
        saveCoordinator.performHydration({
            let draft = store.latestTaskDraft(taskId: source.id)
            form.load(from: source, draft: draft, timeZone: store.userTimeZone)
            if let draft {
                syncedForm.load(from: source, draft: nil, timeZone: store.userTimeZone)
                baseUpdatedAt = draft.baseUpdatedAt
                saveCoordinator.lastDraftSavedAt = draft.savedAt
                saveCoordinator.recoveredDraft = true
                saveCoordinator.dirty = true
            } else {
                syncedForm = form
                baseUpdatedAt = source.updatedAt
                saveCoordinator.lastDraftSavedAt = nil
                saveCoordinator.recoveredDraft = false
                saveCoordinator.dirty = false
            }
        }, onLatestFinish: { [store, taskId = source.id, existingPatchNonce] in
            if let existingPatchNonce {
                store.consumeExternalTaskPatch(taskId: taskId, nonce: existingPatchNonce)
            }
        })
    }

    private func onFieldEdited() {
        guard !saveCoordinator.isHydrating,
              !saveCoordinator.isDisappeared,
              saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
        saveCoordinator.markEdited()
        saveCoordinator.dirty = true
        let snap = currentDraftSnapshot()
        saveCoordinator.lastDraftSavedAt = snap.savedAt
        store.saveTaskDraft(snap, immediate: false)
        scheduleAutoSave()
    }

    private func scheduleAutoSave(delayNs: UInt64 = 1_500_000_000) {
        saveCoordinator.scheduleAutoSave(after: delayNs) {
            guard saveCoordinator.isSessionValid(store.sessionGeneration),
                  !saveCoordinator.isDisappeared,
                  saveCoordinator.dirty,
                  !saveCoordinator.saving,
                  store.taskConflict(for: task.id) == nil,
                  !form.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            await saveChanges(enforceVersion: true, silent: true)
        }
    }

    /// Computes ONLY the fields that actually differ from `currentServerTask` so concurrent edits on unrelated fields
    /// and sequential self-saves never diff against a stale SwiftUI value snapshot.
    private func buildDiffFields() -> [String: Any] {
        TaskDiffBuilder.diffFields(from: form.diffInput(), against: currentServerTask, timeZone: store.userTimeZone)
    }

    /// Compares two `TaskDetailFormState` snapshots across every field tracked by `TaskDiffBuilder`.
    static func changedFieldKeys(
        from old: TaskDetailFormState,
        to new: TaskDetailFormState,
        timeZone: TimeZone = .current
    ) -> Set<String> {
        var changed = Set<String>()
        if old.title != new.title { changed.insert("title") }
        if old.notes != new.notes { changed.insert("notes") }
        if old.status != new.status { changed.insert("status") }
        if old.priority != new.priority { changed.insert("priority") }
        if old.pinned != new.pinned { changed.insert("pinned") }
        if old.delegable != new.delegable { changed.insert("delegable") }
        let oldMilestone = old.outcomeId.isEmpty ? false : old.isMilestone
        let newMilestone = new.outcomeId.isEmpty ? false : new.isMilestone
        if old.isMilestone != new.isMilestone || oldMilestone != newMilestone {
            changed.insert("isMilestone")
        }
        if old.estimateMinutes != new.estimateMinutes { changed.insert("estimateMinutes") }
        if old.listId != new.listId { changed.insert("listId") }
        if old.outcomeId != new.outcomeId { changed.insert("outcomeId") }
        if old.selectedTagIds != new.selectedTagIds { changed.insert("tagIds") }

        let oldHasDate = old.hasDueDate || old.hasStartDate
        let newHasDate = new.hasDueDate || new.hasStartDate
        let allDayChanged = (oldHasDate || newHasDate) && (old.isAllDay != new.isAllDay)
        if allDayChanged {
            changed.insert("isAllDay")
        }

        let dueChanged: Bool = {
            if old.hasDueDate != new.hasDueDate { return true }
            if !new.hasDueDate { return false }
            if old.isAllDay != new.isAllDay { return true }
            if new.isAllDay {
                return VitalDate.ymd(old.dueDate, timeZone: timeZone) != VitalDate.ymd(new.dueDate, timeZone: timeZone)
            }
            return !VitalDate.sameMinute(old.dueDate, new.dueDate, timeZone: timeZone)
        }()
        if dueChanged {
            changed.insert("dueAt")
        }

        let startChanged: Bool = {
            if old.hasStartDate != new.hasStartDate { return true }
            if !new.hasStartDate { return false }
            if allDayChanged { return true }
            if new.isAllDay {
                return VitalDate.ymd(old.startDate, timeZone: timeZone) != VitalDate.ymd(new.startDate, timeZone: timeZone)
            }
            return !VitalDate.sameMinute(old.startDate, new.startDate, timeZone: timeZone)
        }()
        if startChanged {
            changed.insert("startAt")
        }

        let oldReminder = old.hasDueDate ? old.reminderMode : "none"
        let newReminder = new.hasDueDate ? new.reminderMode : "none"
        if oldReminder != newReminder {
            changed.insert("reminderMode")
            if oldReminder == "offset" || newReminder == "offset" {
                changed.insert("reminderOffsetMinutes")
            }
            if oldReminder == "custom" || newReminder == "custom" {
                changed.insert("reminderAt")
            }
        } else if newReminder == "offset" && old.reminderOffsetMinutes != new.reminderOffsetMinutes {
            changed.insert("reminderMode")
            changed.insert("reminderOffsetMinutes")
        } else if newReminder == "custom" && !VitalDate.sameMinute(old.customReminderDate, new.customReminderDate, timeZone: timeZone) {
            changed.insert("reminderMode")
            changed.insert("reminderAt")
        }

        let oldRecurrence = old.hasDueDate ? old.recurrenceKind : ""
        let newRecurrence = new.hasDueDate ? new.recurrenceKind : ""
        if oldRecurrence != newRecurrence {
            changed.insert("recurrenceKind")
        }

        return changed
    }

    static func rebaseExternalPatch(
        form: TaskDetailFormState,
        syncedForm: TaskDetailFormState,
        baseline: VitalTask,
        baseUpdatedAt: String,
        notice: VitalStore.ExternalTaskPatchNotice,
        timeZone: TimeZone = .current
    ) -> (rebasedForm: TaskDetailFormState, fieldsToFlush: [String: Any])? {
        guard !baseUpdatedAt.isEmpty, notice.previousUpdatedAt == baseUpdatedAt else { return nil }
        let normalizedExternal = normalizedFieldGroups(notice.changedFields)
        let localEditedKeys = changedFieldKeys(from: syncedForm, to: form, timeZone: timeZone)
        let normalizedLocal = normalizedFieldGroups(localEditedKeys)
        guard normalizedExternal.isDisjoint(with: normalizedLocal) else { return nil }
        var rebasedForm = form
        rebasedForm.applyExternalPatch(from: baseline, changedFields: notice.changedFields)
        let fieldsToFlush = TaskDiffBuilder.diffFields(
            from: rebasedForm.diffInput(),
            against: baseline,
            timeZone: timeZone
        )
        return (rebasedForm, fieldsToFlush)
    }

    static func normalizedFieldGroups(_ keys: Set<String>) -> Set<String> {
        var result = Set<String>()
        result.reserveCapacity(keys.count)
        for key in keys {
            switch key {
            case "dueYmd": result.insert("dueAt")
            case "recurrenceKind": result.insert("recurrence")
            default: result.insert(key)
            }
        }
        return result
    }

    private func applyExternalFields(from existing: TaskDraft, changedFields: Set<String>, to snapshot: inout TaskDraft) {
        if changedFields.contains("listId") { snapshot.listId = existing.listId }
        if changedFields.contains("pinned") { snapshot.pinned = existing.pinned }
        if changedFields.contains("priority") { snapshot.priority = existing.priority }
        if changedFields.contains("status") { snapshot.status = existing.status }
        if changedFields.contains("dueAt") || changedFields.contains("dueYmd") { snapshot.dueAtISO = existing.dueAtISO }
        if changedFields.contains("startAt") { snapshot.startAtISO = existing.startAtISO }
        if changedFields.contains("isAllDay") { snapshot.isAllDay = existing.isAllDay }
        if changedFields.contains("reminderMode") { snapshot.reminderMode = existing.reminderMode }
        if changedFields.contains("reminderOffsetMinutes") { snapshot.reminderOffsetMinutes = existing.reminderOffsetMinutes }
        if changedFields.contains("reminderAt") || changedFields.contains("reminderMode") {
            snapshot.reminderAtISO = existing.reminderAtISO
        }
        if changedFields.contains("recurrenceKind") || changedFields.contains("recurrence") {
            snapshot.recurrenceKind = existing.recurrenceKind
        }
    }

    private func syncUnmodifiedFields(
        from updated: VitalTask,
        excluding excludedKeys: Set<String>,
        syncedBaseline: TaskDetailFormState? = nil,
        sentKeys: Set<String>? = nil
    ) {
        saveCoordinator.performHydration {
            form.syncUnmodifiedFields(from: updated, excluding: excludedKeys)
            if var nextSynced = syncedBaseline {
                nextSynced.syncUnmodifiedFields(from: updated, excluding: sentKeys ?? excludedKeys)
                syncedForm = nextSynced
            } else {
                syncedForm = form
            }
        }
    }

    private func openLinkedEntity(kind: String, id: String) {
        if kind == "task" {
            if let onSelectTask {
                onSelectTask(id)
            } else {
                store.openFromNotificationURL("/todos?task=\(id)")
            }
        } else if kind == "inbox" {
            store.openFromNotificationURL("/inbox/\(id)")
        }
    }

    private func reloadLatestFromConflict() {
        guard !saveCoordinator.saving, !saveCoordinator.isDisappeared else { return }
        saveCoordinator.commitActiveIME(resignFirstResponder: true)
        saveCoordinator.cancelAutoSave()
        saveCoordinator.saving = true
        Task {
            defer {
                if !saveCoordinator.isDisappeared {
                    saveCoordinator.saving = false
                }
            }
            if let fresh = await store.reloadSingleTask(id: task.id) {
                guard !saveCoordinator.isDisappeared,
                      saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
                loadFrom(fresh)
            }
        }
    }

    private func toggleCompletionFromEditor() async {
        guard !saveCoordinator.isDisappeared else { return }
        saveCoordinator.commitActiveIME(resignFirstResponder: true)
        saveCoordinator.cancelAutoSave()
        if saveCoordinator.dirty {
            await saveChanges(enforceVersion: true, silent: true, showErrorToast: true)
            guard !saveCoordinator.isDisappeared, !saveCoordinator.dirty, store.taskConflict(for: task.id) == nil else { return }
        }
        saveCoordinator.saving = true
        let target = currentServerTask
        await store.toggleTaskCompletion(target)
        guard !saveCoordinator.isDisappeared else { return }
        saveCoordinator.saving = false
        // Reload entire server state (including rolled-forward `dueDate`/`startDate` on recurring tasks!).
        if let fresh = store.cachedTask(id: task.id) {
            loadFrom(fresh)
        }
    }

    private func saveChanges(enforceVersion: Bool, silent: Bool, showErrorToast: Bool? = nil) async {
        guard saveCoordinator.isSessionValid(store.sessionGeneration) else { return }
        if !silent {
            saveCoordinator.commitActiveIME(resignFirstResponder: true)
        }
        if saveCoordinator.saving {
            saveCoordinator.coalescePendingSave(
                enforceVersion: enforceVersion,
                silent: silent,
                showErrorToast: showErrorToast
            )
            return
        }
        let cleanTitle = form.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            if showErrorToast ?? !silent { store.showToast("任务标题不能为空", isError: true) }
            return
        }
        saveCoordinator.cancelAutoSave()
        let baseline = currentServerTask
        let fields = buildDiffFields()
        guard !fields.isEmpty else {
            let wasDirty = saveCoordinator.dirty
            let savedAtBefore = saveCoordinator.lastDraftSavedAt
            syncedForm = form
            saveCoordinator.markClean()
            if savedAtBefore == nil || store.latestTaskDraft(taskId: baseline.id)?.savedAt == savedAtBefore {
                store.clearTaskDraft(taskId: baseline.id)
            }
            if wasDirty && !silent {
                store.showToast("任务已保存")
            }
            return
        }
        let sentVersion = saveCoordinator.editVersion
        let savedAtBefore = saveCoordinator.lastDraftSavedAt
        let formBeforeSave = form
        saveCoordinator.saving = true
        let updated = await store.updateTask(
            baseline,
            fields: fields,
            enforceVersion: enforceVersion,
            expectedUpdatedAt: baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt,
            silentToast: silent,
            showErrorToast: showErrorToast,
            draftMode: .preserveEditorManaged,
            keepSelectedInPlace: !isDrawer
        )
        guard saveCoordinator.isSessionValid(store.sessionGeneration) else { return }

        if saveCoordinator.isDisappeared {
            if let updated {
                if saveCoordinator.isSaveCurrent(sentVersion: sentVersion) {
                    if savedAtBefore == nil || store.latestTaskDraft(taskId: baseline.id)?.savedAt == savedAtBefore {
                        store.clearTaskDraft(taskId: baseline.id)
                    }
                } else if store.latestTaskDraft(taskId: baseline.id)?.savedAt == saveCoordinator.lastDraftSavedAt,
                          store.taskConflict(for: baseline.id) == nil {
                    let latestTitle = form.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    var effectiveForm = form
                    if !enforceVersion {
                        let inFlightEdited = Self.changedFieldKeys(from: formBeforeSave, to: form, timeZone: store.userTimeZone)
                        effectiveForm.syncUnmodifiedFields(from: updated, excluding: Set(fields.keys).union(inFlightEdited))
                    }
                    let remainingFields = TaskDiffBuilder.diffFields(
                        from: effectiveForm.diffInput(),
                        against: updated,
                        timeZone: store.userTimeZone
                    )
                    if !latestTitle.isEmpty && !remainingFields.isEmpty {
                        let rebasedSnap = effectiveForm.draftSnapshot(
                            baseline: updated,
                            baseUpdatedAt: updated.updatedAt,
                            timeZone: store.userTimeZone
                        )
                        store.saveTaskDraft(rebasedSnap, immediate: true)
                        store.flushDetachedTaskEdit(
                            taskId: baseline.id,
                            baseline: updated,
                            fields: remainingFields,
                            expectedUpdatedAt: updated.updatedAt,
                            snapshotSavedAt: rebasedSnap.savedAt
                        )
                    }
                }
            }
            return
        }

        saveCoordinator.saving = false

        if let updated {
            baseUpdatedAt = updated.updatedAt
            if saveCoordinator.isSaveCurrent(sentVersion: sentVersion) {
                // Do NOT call `loadFrom` on regular self-save — avoids flipping `isHydrating` and swallowing rapid typing.
                saveCoordinator.markClean()
                if savedAtBefore == nil || store.latestTaskDraft(taskId: baseline.id)?.savedAt == savedAtBefore {
                    store.clearTaskDraft(taskId: baseline.id)
                }
                // On force-override save, pull back any remote fields we didn't overwrite so future edits won't clobber them.
                if !enforceVersion {
                    syncUnmodifiedFields(from: updated, excluding: Set(fields.keys))
                } else {
                    syncedForm = form
                }
            } else {
                // Newer edits or an explicit follow-up save arrived while PATCH was in flight — preserve them & flush promptly!
                if !enforceVersion {
                    let sentKeys = Set(fields.keys)
                    let inFlightEdited = Self.changedFieldKeys(from: formBeforeSave, to: form, timeZone: store.userTimeZone)
                    syncUnmodifiedFields(
                        from: updated,
                        excluding: sentKeys.union(inFlightEdited),
                        syncedBaseline: formBeforeSave,
                        sentKeys: sentKeys
                    )
                } else {
                    syncedForm = formBeforeSave
                }
                let pending = saveCoordinator.takePendingSave()
                let snap = currentDraftSnapshot()
                saveCoordinator.lastDraftSavedAt = snap.savedAt
                store.saveTaskDraft(snap, immediate: false)
                if let pending, store.taskConflict(for: task.id) == nil || !pending.enforceVersion {
                    await saveChanges(
                        enforceVersion: pending.enforceVersion,
                        silent: pending.silent,
                        showErrorToast: pending.showErrorToast
                    )
                } else {
                    scheduleAutoSave(delayNs: 900_000_000)
                }
            }
        } else {
            if let pending = saveCoordinator.takePendingSave(), !pending.enforceVersion {
                await saveChanges(
                    enforceVersion: false,
                    silent: pending.silent,
                    showErrorToast: pending.showErrorToast
                )
            }
        }
    }
}
