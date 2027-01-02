import AppKit
import Foundation
import Observation
import SwiftUI

/// Manages AI task-decomposition and execution-plan draft proposals, polling, and settlement.
@MainActor
@Observable
final class TaskAgentProposalsController {
    var proposals = VitalStore.TaskAgentProposals()
    var aiActionBusy: Bool = false
    var draftPollTimedOut: Bool = false

    @ObservationIgnored private var draftPollTask: Task<Void, Never>?
    @ObservationIgnored private var draftPollToken: UUID = UUID()
    @ObservationIgnored private var proposalsFetchNonce: Int = 0

    func reset() {
        proposalsFetchNonce += 1
        draftPollTask?.cancel()
        draftPollTask = nil
        draftPollTimedOut = false
        proposals.draftStatus = "idle"
        proposals.draftAction = nil
    }

    func cancelPolling() {
        draftPollTask?.cancel()
        draftPollTask = nil
    }

    func refresh(
        task: VitalTask,
        store: VitalStore,
        saveCoordinator: DocumentSaveCoordinator
    ) async {
        guard !saveCoordinator.isDisappeared else { return }
        proposalsFetchNonce += 1
        let nonce = proposalsFetchNonce
        let current = store.cachedTask(id: task.id) ?? task
        let next = await store.fetchTaskAgentProposals(task: current)
        guard !Task.isCancelled, !saveCoordinator.isDisappeared, proposalsFetchNonce == nonce else { return }
        proposals = next
        if next.draftStatus == "queued" {
            draftPollTimedOut = false
            if draftPollTask == nil {
                startPolling(task: task, store: store, saveCoordinator: saveCoordinator)
            }
        } else {
            draftPollTimedOut = false
            draftPollTask?.cancel()
            draftPollTask = nil
        }
    }

    private func startPolling(
        task: VitalTask,
        store: VitalStore,
        saveCoordinator: DocumentSaveCoordinator
    ) {
        draftPollTask?.cancel()
        let pollId = UUID()
        draftPollToken = pollId
        draftPollTimedOut = false
        draftPollTask = Task { [weak self] in
            defer {
                if let self, self.draftPollToken == pollId {
                    self.draftPollTask = nil
                }
            }
            for _ in 0..<15 {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self, !Task.isCancelled, !saveCoordinator.isDisappeared else { return }
                self.proposalsFetchNonce += 1
                let nonce = self.proposalsFetchNonce
                let current = store.cachedTask(id: task.id) ?? task
                let next = await store.fetchTaskAgentProposals(task: current)
                guard !Task.isCancelled, !saveCoordinator.isDisappeared, self.proposalsFetchNonce == nonce else { return }
                self.proposals = next
                if next.draftStatus != "queued" {
                    self.draftPollTimedOut = false
                    return
                }
            }
            if let self, !Task.isCancelled && !saveCoordinator.isDisappeared && self.proposals.draftStatus == "queued" {
                self.draftPollTimedOut = true
            }
        }
    }

    func triggerDraft(
        task: VitalTask,
        store: VitalStore,
        saveCoordinator: DocumentSaveCoordinator,
        isDelegable: () -> Bool,
        saveBeforeAction: () async -> Void
    ) async {
        guard !aiActionBusy, !saveCoordinator.isDisappeared else { return }
        saveCoordinator.commitActiveIME(resignFirstResponder: true)
        aiActionBusy = true
        defer { if !saveCoordinator.isDisappeared { aiActionBusy = false } }
        draftPollTimedOut = false
        saveCoordinator.cancelAutoSave()
        if saveCoordinator.dirty {
            await saveBeforeAction()
            guard !saveCoordinator.isDisappeared, !saveCoordinator.dirty, store.taskConflict(for: task.id) == nil else { return }
        }
        let current = store.cachedTask(id: task.id) ?? task
        guard !saveCoordinator.isDisappeared,
              isDelegable(),
              current.delegable == true,
              store.taskConflict(for: task.id) == nil else { return }
        proposalsFetchNonce += 1
        if let trigger = await store.triggerTaskDraft(taskId: task.id) {
            guard !saveCoordinator.isDisappeared else { return }
            if trigger.status == "queued" {
                proposals.draftStatus = "queued"
                proposals.draftAction = nil
            } else if let action = trigger.action {
                proposals.draftStatus = trigger.status
                proposals.draftAction = action
            }
            await refresh(task: task, store: store, saveCoordinator: saveCoordinator)
        }
    }

    func settle(
        _ action: AgentAction,
        feedback: String,
        task: VitalTask,
        store: VitalStore,
        saveCoordinator: DocumentSaveCoordinator,
        saveBeforeAction: () async -> Void,
        onAcceptedFreshTask: (VitalTask) -> Void
    ) async {
        guard !aiActionBusy, !saveCoordinator.isDisappeared else { return }
        aiActionBusy = true
        defer { if !saveCoordinator.isDisappeared { aiActionBusy = false } }
        if feedback == "accepted" {
            saveCoordinator.commitActiveIME(resignFirstResponder: true)
            saveCoordinator.cancelAutoSave()
            if saveCoordinator.dirty {
                await saveBeforeAction()
                guard !saveCoordinator.isDisappeared, !saveCoordinator.dirty, store.taskConflict(for: task.id) == nil else { return }
            }
            guard !saveCoordinator.isDisappeared, store.taskConflict(for: task.id) == nil else { return }
            let sentEditVersion = saveCoordinator.editVersion
            saveCoordinator.saving = true
            let current = store.cachedTask(id: task.id) ?? task
            let fresh = await store.settleAgentAction(action, task: current, feedback: feedback)
            guard !saveCoordinator.isDisappeared else { return }
            saveCoordinator.saving = false
            if let fresh, saveCoordinator.editVersion == sentEditVersion {
                store.clearTaskDraft(taskId: task.id)
                saveCoordinator.lastDraftSavedAt = nil
                onAcceptedFreshTask(fresh)
            }
        } else {
            let current = store.cachedTask(id: task.id) ?? task
            _ = await store.settleAgentAction(action, task: current, feedback: feedback)
            guard !saveCoordinator.isDisappeared else { return }
        }
        await refresh(task: task, store: store, saveCoordinator: saveCoordinator)
    }
}

/// Inline AI assistant proposal cards (decompose & execution plan draft) inside `TaskDetailEditor`.
struct TaskAgentProposalsCard: View {
    let task: VitalTask
    let delegable: Bool
    let status: TaskStatus
    let saving: Bool
    let controller: TaskAgentProposalsController
    let onRefresh: () -> Void
    let onTriggerDraft: () -> Void
    let onSettle: (AgentAction, String) -> Void

    private var canShowAIDraftCard: Bool {
        delegable
            && (task.status == .todo || task.status == .doing)
            && status != .canceled
            && task.habitId == nil
            && task.calendarKey == nil
    }

    var body: some View {
        let decomposeAction = controller.proposals.decomposeAction
        let showDraft = canShowAIDraftCard
        if decomposeAction != nil || showDraft {
            VStack(alignment: .leading, spacing: 10) {
                if let decomposeAction {
                    decomposeProposalCard(decomposeAction)
                }
                if showDraft {
                    draftProposalCard
                }
            }
        }
    }

    private func decomposeProposalCard(_ action: AgentAction) -> some View {
        let proposedSubtasks = action.payload?.subtasks ?? []
        let deferCount = action.payload?.deferCount
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(deferCount.map { "已顺延 \($0) 次 · AI 建议拆解为子任务" } ?? "AI 建议将该任务拆解为子任务")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
            }

            if !proposedSubtasks.isEmpty {
                proposedSubtasksList(proposedSubtasks)
            } else if let summary = action.payloadSummary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
            }

            HStack(spacing: 8) {
                Button {
                    DocumentSaveCoordinator.commitActiveIME(resignFirstResponder: true)
                    onSettle(action, "accepted")
                } label: {
                    HStack(spacing: 5) {
                        if controller.aiActionBusy {
                            ProgressView().controlSize(.mini).tint(Theme.onAccent)
                        }
                        Text("采纳并生成子任务")
                    }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .disabled(controller.aiActionBusy || saving)

                Button("忽略") {
                    onSettle(action, "dismissed")
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(controller.aiActionBusy)

                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(12)
        .background(Theme.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var draftProposalCard: some View {
        let draftAction = controller.proposals.draftAction
        let draftText = draftAction?.payload?.draft?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let proposedSubtasks = draftAction?.payload?.subtasks ?? []
        if let draftAction, (!draftText.isEmpty || !proposedSubtasks.isEmpty) {
            let acceptLabel = draftText.isEmpty
                ? "采纳并生成子任务"
                : (!proposedSubtasks.isEmpty ? "采纳计划与子任务" : "采纳到备注")
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text("AI 起草的执行计划")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                }

                if !draftText.isEmpty {
                    Text(draftText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if !proposedSubtasks.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("建议子任务")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                        proposedSubtasksList(proposedSubtasks)
                    }
                    .padding(.top, draftText.isEmpty ? 0 : 2)
                }

                HStack(spacing: 8) {
                    Button {
                        DocumentSaveCoordinator.commitActiveIME(resignFirstResponder: true)
                        onSettle(draftAction, "accepted")
                    } label: {
                        HStack(spacing: 5) {
                            if controller.aiActionBusy {
                                ProgressView().controlSize(.mini).tint(Theme.onAccent)
                            }
                            Text(acceptLabel)
                        }
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(controller.aiActionBusy || saving)

                    Button("忽略") {
                        onSettle(draftAction, "dismissed")
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(controller.aiActionBusy)

                    Spacer()
                }
                .padding(.top, 2)
            }
            .padding(12)
            .background(Theme.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else if controller.proposals.draftStatus == "queued" && controller.draftPollTimedOut {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.badge.questionmark")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.warning)
                    Text("起草耗时较长，可点击刷新状态或重新起草")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                HStack(spacing: 8) {
                    Button("刷新状态", action: onRefresh)
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .disabled(controller.aiActionBusy || saving)

                    Button(action: onTriggerDraft) {
                        HStack(spacing: 4) {
                            if controller.aiActionBusy {
                                ProgressView().controlSize(.mini).tint(Theme.accent)
                            }
                            Text("重新起草")
                        }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(controller.aiActionBusy || saving)

                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.warningSoft.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else if controller.proposals.draftStatus == "queued" {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.accent)
                Text("AI 正在起草执行计划…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text("完成后自动展示")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.selected.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            let isFailed = controller.proposals.draftStatus == "failed"
            HStack(spacing: 8) {
                Image(systemName: isFailed ? "exclamationmark.circle" : "sparkles")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isFailed ? Theme.warning : Theme.accent)
                Text(isFailed ? "上次起草未完成，可重新尝试" : "AI 助手可起草执行计划")
                    .font(.system(size: 12.5))
                    .foregroundStyle(isFailed ? Theme.muted : Theme.ink)
                Spacer()
                Button(action: onTriggerDraft) {
                    HStack(spacing: 4) {
                        if controller.aiActionBusy {
                            ProgressView().controlSize(.mini).tint(Theme.accent)
                        }
                        Text(isFailed ? "重新起草" : "起草计划")
                    }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(controller.aiActionBusy || saving)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .vitalSubtleSurface(cornerRadius: 10)
        }
    }

    private func proposedSubtasksList(_ items: [AgentSubtaskProposal]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(spacing: 8) {
                    Text("\(index + 1). \(item.title)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let mins = item.estimateMinutes, mins > 0 {
                        Text("\(mins)m")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.tertiary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.surfaceMuted, in: Capsule())
                    }
                }
            }
        }
    }
}
