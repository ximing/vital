import Foundation
import XCTest
@testable import VitalMac

@MainActor
final class FeatureEdgeFixTests: XCTestCase {
    // MARK: - Helpers

    private func makeTask(
        id: String = "task-1",
        listId: String = "list-1",
        title: String = "Plan roadmap",
        notes: String = "Initial notes",
        status: TaskStatus = .todo,
        priority: Int = 3,
        pinned: Bool = false,
        dueAt: String? = nil,
        startAt: String? = nil,
        isAllDay: Bool = true,
        updatedAt: String = "2027-01-01T00:00:00Z"
    ) -> VitalTask {
        VitalTask(
            id: id,
            listId: listId,
            parentId: nil,
            outcomeId: nil,
            title: title,
            notes: notes,
            status: status,
            priority: priority,
            pinned: pinned,
            estimateMinutes: nil,
            deferCount: 0,
            delegable: false,
            habitId: nil,
            habitSeq: nil,
            calendarKey: nil,
            agentScheduled: false,
            isMilestone: false,
            dueAt: dueAt,
            startAt: startAt,
            reminderMode: nil,
            reminderOffsetMinutes: nil,
            reminderAt: nil,
            isAllDay: isAllDay,
            timezone: "Asia/Shanghai",
            recurrence: nil,
            recurrenceKind: nil,
            recurrenceDtstart: nil,
            completedAt: nil,
            completionId: nil,
            sortOrder: 0,
            tagIds: [],
            deletedAt: nil,
            createdAt: "2027-01-01T00:00:00Z",
            updatedAt: updatedAt
        )
    }

    private func makeInboxItem(id: String, title: String) -> InboxItem {
        InboxItem(
            id: id,
            title: title,
            outcomeId: nil,
            originalUrl: nil,
            canonicalUrl: nil,
            extractedText: nil,
            excerpt: nil,
            byline: nil,
            siteName: nil,
            status: "unread",
            source: "manual",
            capturedAt: "2027-01-01T08:00:00Z",
            readAt: nil,
            convertedTaskId: nil,
            tagIds: [],
            assets: nil,
            deletedAt: nil,
            createdAt: "2027-01-01T08:00:00Z",
            updatedAt: "2027-01-01T08:00:00Z"
        )
    }

    private func makeReportListItem(id: String, title: String, revision: Int = 1) -> ReportListItem {
        ReportListItem(
            id: id,
            type: .daily,
            periodStart: "2027-01-01",
            periodEnd: "2027-01-02",
            title: title,
            revision: revision,
            snapshotAt: nil,
            createdAt: "2027-01-01T00:00:00Z",
            updatedAt: "2027-01-01T00:00:00Z"
        )
    }

    private func makeOutcome(id: String, name: String) -> VitalOutcome {
        VitalOutcome(
            id: id,
            name: name,
            status: "active",
            createdBy: nil,
            ruleSignal: nil,
            ruleNextStep: nil,
            agentHeadline: nil,
            agentSuggestion: nil,
            agentState: nil,
            agentUpdatedAt: nil,
            lastActivityAt: nil,
            sortOrder: 0,
            openTaskCount: 1,
            completedLast7d: 0,
            materialCount: 0,
            milestoneDone: 0,
            milestoneTotal: 0
        )
    }

    // MARK: - B1 & B8: TaskDetailEditor.changedFieldKeys & External-Patch Rebase

    func testChangedFieldKeysTracksDiffBuilderFieldsAndIgnoresUnsetDates() {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let baseTask = makeTask(dueAt: nil, startAt: nil, isAllDay: true)

        var oldForm = TaskDetailFormState()
        oldForm.load(from: baseTask, draft: nil, timeZone: tz)
        var newForm = TaskDetailFormState()
        newForm.load(from: baseTask, draft: nil, timeZone: tz)
        // Mutating unused date storage when hasDueDate/hasStartDate/reminderMode are inactive must not produce phantom diffs.
        newForm.dueDate = oldForm.dueDate.addingTimeInterval(3600)
        newForm.startDate = oldForm.startDate.addingTimeInterval(7200)
        newForm.customReminderDate = oldForm.customReminderDate.addingTimeInterval(1800)

        XCTAssertTrue(TaskDetailEditor.changedFieldKeys(from: oldForm, to: newForm, timeZone: tz).isEmpty)

        newForm.title = "Updated title"
        newForm.notes = "Updated notes"
        newForm.status = .doing
        newForm.priority = 1
        newForm.pinned = true
        newForm.delegable = true
        newForm.estimateMinutes = 45
        newForm.listId = "list-2"
        newForm.outcomeId = "out-1"
        newForm.isMilestone = true
        newForm.selectedTagIds = ["tag-a"]
        newForm.hasDueDate = true
        newForm.isAllDay = false
        newForm.dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        newForm.hasStartDate = true
        newForm.startDate = Date(timeIntervalSince1970: 1_799_996_400)
        newForm.reminderMode = "offset"
        newForm.reminderOffsetMinutes = 30
        newForm.recurrenceKind = "daily"

        let keys = TaskDetailEditor.changedFieldKeys(from: oldForm, to: newForm, timeZone: tz)
        let expected: Set<String> = [
            "title", "notes", "status", "priority", "pinned", "delegable",
            "isMilestone", "estimateMinutes", "listId", "outcomeId", "tagIds",
            "isAllDay", "dueAt", "startAt", "reminderMode", "reminderOffsetMinutes", "recurrenceKind"
        ]
        XCTAssertEqual(keys, expected)
    }

    func testExternalPatchDisjointRebaseDoesNotPoisonLocalNotesDiff() {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let serverV1 = makeTask(
            id: "t-rebase",
            title: "Spec review",
            notes: "Original notes",
            pinned: false,
            updatedAt: "2027-01-01T10:00:00Z"
        )
        var syncedForm = TaskDetailFormState()
        syncedForm.load(from: serverV1, draft: nil, timeZone: tz)
        var form = syncedForm
        // User edits ONLY notes locally.
        form.notes = "Edited notes before close"

        // Unapplied external patch flipped `pinned` on the server (v1 -> v2).
        let serverV2 = makeTask(
            id: "t-rebase",
            title: "Spec review",
            notes: "Original notes",
            pinned: true,
            updatedAt: "2027-01-01T10:01:00Z"
        )
        let notice = VitalStore.ExternalTaskPatchNotice(
            taskId: serverV1.id,
            previousUpdatedAt: serverV1.updatedAt,
            updatedAt: serverV2.updatedAt,
            changedFields: ["pinned"]
        )

        // Confirm naïve diff against serverV2 WOULD falsely include `"pinned": false`.
        let naiveDiff = TaskDiffBuilder.diffFields(from: form.diffInput(), against: serverV2, timeZone: tz)
        XCTAssertEqual(Set(naiveDiff.keys), ["notes", "pinned"])

        // Disjoint rebase must compare `form` vs `syncedForm` (`{"notes"}`), rebase `pinned` from `serverV2`,
        // and emit ONLY `notes` so the external pin is never clobbered.
        let rebased = TaskDetailEditor.rebaseExternalPatch(
            form: form,
            syncedForm: syncedForm,
            baseline: serverV2,
            baseUpdatedAt: serverV1.updatedAt,
            notice: notice,
            timeZone: tz
        )
        XCTAssertNotNil(rebased)
        XCTAssertEqual(rebased?.rebasedForm.pinned, true)
        XCTAssertEqual(rebased?.rebasedForm.notes, "Edited notes before close")
        XCTAssertEqual(Set(rebased?.fieldsToFlush.keys.map { $0 } ?? []), ["notes"])
        XCTAssertEqual(rebased?.fieldsToFlush["notes"] as? String, "Edited notes before close")
        XCTAssertNil(rebased?.fieldsToFlush["pinned"])

        // Overlapping local edit (same normalized field group) must refuse to auto-rebase.
        var conflictingForm = form
        conflictingForm.pinned = true
        let blocked = TaskDetailEditor.rebaseExternalPatch(
            form: conflictingForm,
            syncedForm: syncedForm,
            baseline: serverV2,
            baseUpdatedAt: serverV1.updatedAt,
            notice: notice,
            timeZone: tz
        )
        XCTAssertNil(blocked)
    }

    func testForceOverrideInFlightTypingSyncsUnmodifiedRemoteFieldsWithoutClobberingLocalEdits() {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let initial = makeTask(id: "t-force", title: "Old", notes: "Old notes", priority: 3, pinned: false)
        var formBeforeSave = TaskDetailFormState()
        formBeforeSave.load(from: initial, draft: nil, timeZone: tz)
        formBeforeSave.title = "Force saved title"

        // User continues typing notes while the force-override PATCH for `title` is in flight.
        var liveForm = formBeforeSave
        liveForm.notes = "Typed during PATCH"

        // Server response includes remote changes to `priority` and `pinned` that we did not send.
        let updated = makeTask(
            id: "t-force",
            title: "Force saved title",
            notes: "Old notes",
            priority: 1,
            pinned: true,
            updatedAt: "2027-01-01T10:05:00Z"
        )
        let sentKeys: Set<String> = ["title"]
        let inFlightEdited = TaskDetailEditor.changedFieldKeys(from: formBeforeSave, to: liveForm, timeZone: tz)
        XCTAssertEqual(inFlightEdited, ["notes"])

        liveForm.syncUnmodifiedFields(from: updated, excluding: sentKeys.union(inFlightEdited))
        var nextSynced = formBeforeSave
        nextSynced.syncUnmodifiedFields(from: updated, excluding: sentKeys)

        XCTAssertEqual(liveForm.title, "Force saved title")
        XCTAssertEqual(liveForm.notes, "Typed during PATCH")
        XCTAssertEqual(liveForm.priority, 1)
        XCTAssertEqual(liveForm.pinned, true)
        XCTAssertEqual(TaskDetailEditor.changedFieldKeys(from: nextSynced, to: liveForm, timeZone: tz), ["notes"])
    }

    // MARK: - B2: ScheduleTimedBlockView Drag Bounds & Visual Y Alignment

    func testScheduleDragMaxDeltaAndVisualTopYAlignment() {
        let hourHeight: CGFloat = 54
        let maxColumnY = hourHeight * 24

        // 1. 15-minute intra-day block at 23:30–23:45 must still allow dragging forward +15m to 23:45.
        let shortLateTop = 23.0 * 60.0 + 30.0 // 1410
        let shortLateBounds = ScheduleTimedBlockView.dragDeltaBounds(topMinutes: shortLateTop)
        XCTAssertEqual(shortLateBounds.minDelta, -1410)
        XCTAssertEqual(shortLateBounds.maxDelta, 15)
        let shortLateY = ScheduleTimedBlockView.visualTopY(
            topMinutes: shortLateTop,
            dragDeltaMinutes: 0,
            hourHeight: hourHeight
        )
        XCTAssertEqual(shortLateY, CGFloat(shortLateTop / 60.0) * hourHeight, accuracy: 0.001)

        // 2. Overnight block 23:00–00:30 (topMinutes = 1380) must allow forward drag up to +45m
        //    and its visual top edge must track rawY accurately (not stay pinned at 23:00).
        let overnightTop = 23.0 * 60.0 // 1380
        let overnightBounds = ScheduleTimedBlockView.dragDeltaBounds(topMinutes: overnightTop)
        XCTAssertEqual(overnightBounds.maxDelta, 45)
        let overnightRawY30 = CGFloat((overnightTop + 30.0) / 60.0) * hourHeight
        let overnightVisualY30 = ScheduleTimedBlockView.visualTopY(
            topMinutes: overnightTop,
            dragDeltaMinutes: 30,
            hourHeight: hourHeight
        )
        XCTAssertEqual(overnightVisualY30, overnightRawY30, accuracy: 0.001)
        let overnightVisualY45 = ScheduleTimedBlockView.visualTopY(
            topMinutes: overnightTop,
            dragDeltaMinutes: 45,
            hourHeight: hourHeight
        )
        XCTAssertEqual(overnightVisualY45, maxColumnY - 22, accuracy: 0.001)

        // 3. >24h middle segment 00:00–24:00 (topMinutes = 0) must allow forward drag
        //    and track rawY directly as it moves down the column.
        let fullDayBounds = ScheduleTimedBlockView.dragDeltaBounds(topMinutes: 0)
        XCTAssertEqual(fullDayBounds.minDelta, 0)
        XCTAssertEqual(fullDayBounds.maxDelta, 1425)
        let fullDayRawY120 = CGFloat(120.0 / 60.0) * hourHeight
        let fullDayVisualY120 = ScheduleTimedBlockView.visualTopY(
            topMinutes: 0,
            dragDeltaMinutes: 120,
            hourHeight: hourHeight
        )
        XCTAssertEqual(fullDayVisualY120, fullDayRawY120, accuracy: 0.001)
    }

    // MARK: - B4 & B6: DocumentSaveCoordinator Coalescing & Reset

    func testCoalescePendingSaveEscalatesErrorToastInBothDirections() {
        // Direction 1: explicit (silent: false, showErrorToast: nil) then silent (silent: true, showErrorToast: false)
        let coordA = DocumentSaveCoordinator(isHydrating: false)
        coordA.coalescePendingSave(enforceVersion: true, silent: false, showErrorToast: nil)
        coordA.coalescePendingSave(enforceVersion: true, silent: true, showErrorToast: false)
        let pendingA = coordA.takePendingSave()
        XCTAssertNotNil(pendingA)
        XCTAssertEqual(pendingA?.enforceVersion, true)
        XCTAssertEqual(pendingA?.silent, false)
        XCTAssertEqual(pendingA?.showErrorToast, true)

        // Direction 2 (reverse): silent (silent: true, showErrorToast: false) then explicit (silent: false, showErrorToast: nil)
        let coordB = DocumentSaveCoordinator(isHydrating: false)
        coordB.coalescePendingSave(enforceVersion: true, silent: true, showErrorToast: false)
        coordB.coalescePendingSave(enforceVersion: true, silent: false, showErrorToast: nil)
        let pendingB = coordB.takePendingSave()
        XCTAssertNotNil(pendingB)
        XCTAssertEqual(pendingB?.enforceVersion, true)
        XCTAssertEqual(pendingB?.silent, false)
        XCTAssertEqual(pendingB?.showErrorToast, true)

        // Neither wants error toast: preserve explicit false without spurious escalation.
        let coordC = DocumentSaveCoordinator(isHydrating: false)
        coordC.coalescePendingSave(enforceVersion: true, silent: true, showErrorToast: nil)
        coordC.coalescePendingSave(enforceVersion: true, silent: true, showErrorToast: false)
        let pendingC = coordC.takePendingSave()
        XCTAssertNotNil(pendingC)
        XCTAssertEqual(pendingC?.silent, true)
        XCTAssertEqual(pendingC?.showErrorToast, false)
    }

    func testResetPendingSaveClearsLeakedForceOverride() {
        let coord = DocumentSaveCoordinator(isHydrating: false)
        coord.coalescePendingSave(enforceVersion: false, silent: false, showErrorToast: true)
        XCTAssertTrue(coord.pendingSaveAfterInFlight)
        XCTAssertFalse(coord.pendingSaveEnforceVersion)

        coord.resetPendingSave()
        XCTAssertFalse(coord.pendingSaveAfterInFlight)
        XCTAssertTrue(coord.pendingSaveEnforceVersion)
        XCTAssertTrue(coord.pendingSaveSilent)
        XCTAssertNil(coord.pendingSaveShowErrorToast)
        XCTAssertNil(coord.takePendingSave())

        // Subsequent pending save on a freshly reloaded document must NOT inherit enforceVersion: false.
        coord.coalescePendingSave(enforceVersion: true, silent: true, showErrorToast: nil)
        let next = coord.takePendingSave()
        XCTAssertEqual(next?.enforceVersion, true)
        XCTAssertEqual(next?.silent, true)
        XCTAssertNil(next?.showErrorToast)
    }

    // MARK: - B3: Store Revision Counters on Same-Count Content Mutations

    func testStoreRevisionsIncrementOnSameCountContentMutations() {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-edge-rev-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = VitalStore(baseStorageDirectory: temp, persistPreferences: false)

        // 1. InboxStore.inboxItemsRevision
        let inboxRev0 = store.inboxStore.inboxItemsRevision
        let inboxA = makeInboxItem(id: "inbox-1", title: "Alpha")
        store.inboxItems = [inboxA]
        let inboxRev1 = store.inboxStore.inboxItemsRevision
        XCTAssertNotEqual(inboxRev0, inboxRev1)
        store.inboxItems = [inboxA]
        XCTAssertEqual(store.inboxStore.inboxItemsRevision, inboxRev1)
        store.inboxItems = [makeInboxItem(id: "inbox-1", title: "Alpha Renamed")]
        XCTAssertEqual(store.inboxItems.count, 1)
        XCTAssertNotEqual(store.inboxStore.inboxItemsRevision, inboxRev1)

        // 2. ReportsStore.reportListRevision
        let reportRev0 = store.reportsStore.reportListRevision
        let repA = makeReportListItem(id: "rep-1", title: "Daily v1", revision: 1)
        store.reportList = [repA]
        let reportRev1 = store.reportsStore.reportListRevision
        XCTAssertNotEqual(reportRev0, reportRev1)
        store.reportList = [repA]
        XCTAssertEqual(store.reportsStore.reportListRevision, reportRev1)
        store.reportList = [makeReportListItem(id: "rep-1", title: "Daily v2", revision: 2)]
        XCTAssertEqual(store.reportList.count, 1)
        XCTAssertNotEqual(store.reportsStore.reportListRevision, reportRev1)

        // 3. TaskStore.outcomesRevision
        let outcomeRev0 = store.taskStore.outcomesRevision
        let outA = makeOutcome(id: "out-1", name: "Q1 Launch")
        store.outcomes = [outA]
        let outcomeRev1 = store.taskStore.outcomesRevision
        XCTAssertNotEqual(outcomeRev0, outcomeRev1)
        store.outcomes = [outA]
        XCTAssertEqual(store.taskStore.outcomesRevision, outcomeRev1)
        store.outcomes = [makeOutcome(id: "out-1", name: "Q1 Launch Updated")]
        XCTAssertEqual(store.outcomes.count, 1)
        XCTAssertNotEqual(store.taskStore.outcomesRevision, outcomeRev1)
    }
}
