import AppKit
import SwiftUI

/// Compact active context badges, selected tags, and "+ 标签" popover for `TaskDetailEditor`.
struct TaskMetadataBadgesView: View {
    let task: VitalTask
    let store: VitalStore
    @Binding var form: TaskDetailFormState
    @Binding var showMoreProperties: Bool
    let isCalendarMirror: Bool
    let isHabitInstance: Bool
    let onFieldEdited: () -> Void

    @State private var showTagPopover: Bool = false
    @State private var newTagName: String = ""

    private var outcomeDisplayName: String? {
        guard !form.outcomeId.isEmpty else { return nil }
        return store.outcomes.first(where: { $0.id == form.outcomeId })?.name ?? "已关闭线程"
    }

    private var selectedTags: [VitalTag] {
        store.tags.filter { form.selectedTagIds.contains($0.id) }
    }

    var body: some View {
        VitalFlowLayout(spacing: 6, lineSpacing: 6) {
            if task.status == .done {
                activeContextBadge(icon: "checkmark.circle.fill", text: "已完成", tint: Theme.accent, bg: Theme.selected)
            } else if form.status == .doing {
                activeContextBadge(icon: "play.circle.fill", text: "进行中", tint: Theme.accent, bg: Theme.selected) {
                    showMoreProperties = true
                }
            } else if form.status == .canceled {
                activeContextBadge(icon: "xmark.circle.fill", text: "已取消", tint: Theme.muted, bg: Theme.surfaceSubtle) {
                    showMoreProperties = true
                }
            }

            if let outcomeName = outcomeDisplayName {
                activeContextBadge(
                    icon: form.isMilestone ? "flag.fill" : "point.3.connected.trianglepath.dotted",
                    text: form.isMilestone ? "\(outcomeName) · 里程碑" : outcomeName,
                    tint: Theme.accent,
                    bg: Theme.selected
                ) {
                    showMoreProperties = true
                }
            }

            if form.estimateMinutes > 0 {
                activeContextBadge(icon: "hourglass", text: form.formattedEstimate, tint: Theme.muted, bg: Theme.surfaceSubtle) {
                    showMoreProperties = true
                }
            }

            if form.delegable && !isHabitInstance && !isCalendarMirror && task.status != .done && form.status != .canceled {
                activeContextBadge(icon: "sparkles", text: "助手可代办", tint: Theme.accent, bg: Theme.selected) {
                    showMoreProperties = true
                }
            }

            if isCalendarMirror {
                activeContextBadge(
                    icon: "calendar.badge.clock",
                    text: "系统日历镜像",
                    tint: Theme.warning,
                    bg: Theme.warningSoft
                )
            }

            if isHabitInstance {
                activeContextBadge(
                    icon: "repeat.circle.fill",
                    text: "每日习惯实例",
                    tint: Theme.accent,
                    bg: Theme.selected
                )
                Button {
                    DocumentSaveCoordinator.commitActiveIME(resignFirstResponder: true)
                    store.closeTaskInspector()
                    store.activeSection = .habits
                    Task { await store.refreshHabits() }
                } label: {
                    HStack(spacing: 4) {
                        Text("前往习惯页")
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Theme.surfaceSubtle, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ForEach(selectedTags) { tag in
                HStack(spacing: 4) {
                    Text("#\(tag.name)")
                        .font(.system(size: 11.5, weight: .medium))
                    Button {
                        form.selectedTagIds.remove(tag.id)
                        onFieldEdited()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Theme.accent.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                    .help("移除标签 #\(tag.name)")
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Theme.selected, in: Capsule())
            }

            Button {
                showTagPopover = true
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                    Text("标签")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Theme.surfaceSubtle, in: Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showTagPopover, arrowEdge: .bottom) {
                tagPickerPopover
            }
        }
    }

    private func activeContextBadge(
        icon: String,
        text: String,
        tint: Color,
        bg: Color,
        onTap: (() -> Void)? = nil
    ) -> some View {
        Group {
            if let onTap {
                Button(action: onTap) {
                    activeContextBadgeLabel(icon: icon, text: text, tint: tint, bg: bg)
                }
                .buttonStyle(.plain)
            } else {
                activeContextBadgeLabel(icon: icon, text: text, tint: tint, bg: bg)
            }
        }
    }

    private func activeContextBadgeLabel(icon: String, text: String, tint: Color, bg: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(bg, in: Capsule())
    }

    private var tagPickerPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选择或新建标签")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.muted)

            if store.tags.isEmpty {
                Text("暂无标签，可在下方新建")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.tertiary)
            } else {
                ScrollView {
                    VitalFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(store.tags) { tag in
                            let on = form.selectedTagIds.contains(tag.id)
                            Button {
                                if on { form.selectedTagIds.remove(tag.id) } else { form.selectedTagIds.insert(tag.id) }
                                onFieldEdited()
                            } label: {
                                HStack(spacing: 4) {
                                    if on {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                    }
                                    Text("#\(tag.name)")
                                        .font(.system(size: 12, weight: on ? .semibold : .regular))
                                }
                                .foregroundStyle(on ? Theme.accent : Theme.ink)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(on ? Theme.selected : Theme.surfaceSubtle, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            }

            VitalDivider(style: .subtle, axis: .horizontal)

            HStack(spacing: 6) {
                VitalTextField(placeholder: "新标签名称…", text: $newTagName, fontSize: 12, onSubmit: createAndAttachTag)
                Button("添加") { createAndAttachTag() }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(newTagName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 268)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private func createAndAttachTag() {
        let name = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        newTagName = ""
        Task {
            if let created = await store.createTag(name: name) {
                form.selectedTagIds.insert(created.id)
                onFieldEdited()
            }
        }
    }
}

/// Collapsible low-frequency metadata properties band (status, outcome, estimate, milestone, delegable).
struct TaskMorePropertiesSection: View {
    let task: VitalTask
    let store: VitalStore
    @Binding var form: TaskDetailFormState
    @Binding var showMoreProperties: Bool
    let saveCoordinator: DocumentSaveCoordinator
    let isCalendarMirror: Bool
    let isHabitInstance: Bool
    let onDelegableDisabled: () -> Void
    let onFieldEdited: () -> Void

    private var configuredCount: Int {
        form.configuredMorePropertiesCount(
            taskStatus: task.status,
            isHabitInstance: isHabitInstance,
            isCalendarMirror: isCalendarMirror
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showMoreProperties.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showMoreProperties ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                        .frame(width: 12)
                    Text("更多属性")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    if configuredCount > 0 {
                        Text("已设 \(configuredCount) 项")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    } else {
                        Text("状态 · 线程 · 估时 · 助手")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .vitalHover(cornerRadius: 7)
            }
            .buttonStyle(.plain)

            if showMoreProperties {
                VStack(alignment: .leading, spacing: 14) {
                    metadataField("任务状态") {
                        if task.status == .done {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.accent)
                                Text("已完成（点击左上角勾选按钮可重新打开）")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.accent)
                            }
                            .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                            .padding(.horizontal, 10)
                            .background(Theme.selected, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else {
                            VitalSegmentedControl(
                                options: [
                                    VitalSegmentedOption(value: TaskStatus.todo, label: "待办"),
                                    VitalSegmentedOption(value: TaskStatus.doing, label: "进行中", tint: Theme.accent),
                                    VitalSegmentedOption(value: TaskStatus.canceled, label: "已取消", tint: Theme.muted),
                                ],
                                selection: $form.status
                            )
                            .onChange(of: form.status) { _, next in
                                if next == .canceled && form.delegable { form.delegable = false }
                                onFieldEdited()
                            }
                        }
                    }

                    HStack(spacing: 12) {
                        metadataField("关联线程") {
                            VitalDropdown(
                                options: [VitalMenuOption(value: "", label: "无")]
                                    + store.outcomes.map {
                                        VitalMenuOption(value: $0.id, label: $0.name, icon: "point.3.connected.trianglepath.dotted")
                                    },
                                selection: $form.outcomeId,
                                placeholder: "无",
                                fallbackLabel: "已关闭线程",
                                leadingIcon: "point.3.connected.trianglepath.dotted"
                            )
                            .onChange(of: form.outcomeId) { _, next in
                                if next.isEmpty && form.isMilestone { form.isMilestone = false }
                                onFieldEdited()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        metadataField("预估耗时") {
                            VitalDropdown(
                                options: form.estimateOptions,
                                selection: $form.estimateMinutes,
                                leadingIcon: "hourglass"
                            )
                            .onChange(of: form.estimateMinutes) { _, _ in onFieldEdited() }
                        }
                        .frame(width: 132)
                    }

                    // Milestone toggle — only appears when linked to an outcome (Web & HarmonyOS pattern)
                    if !form.outcomeId.isEmpty {
                        VitalSwitchRow(
                            title: "标记为里程碑",
                            subtitle: "作为关联线程中的关键交付节点高亮展示",
                            isOn: $form.isMilestone
                        )
                        .onChange(of: form.isMilestone) { _, _ in onFieldEdited() }
                    }

                    let delegableDisabled = isHabitInstance || isCalendarMirror || task.status == .done || task.status == .canceled || form.status == .canceled
                    VitalSwitchRow(
                        title: "允许 AI 助手代办 / 起草计划",
                        subtitle: isHabitInstance ? "习惯实例暂不支持 AI 代办" : (isCalendarMirror ? "系统日历镜像暂不支持 AI 代办" : "授权助手为该任务生成执行计划与拆解建议"),
                        isOn: $form.delegable
                    )
                    .disabled(delegableDisabled)
                    .opacity(delegableDisabled ? 0.45 : 1.0)
                    .onChange(of: form.delegable) { _, next in
                        if !saveCoordinator.isHydrating && !next {
                            onDelegableDisabled()
                        }
                        onFieldEdited()
                    }
                }
                .padding(14)
                .vitalSubtleSurface(cornerRadius: 12)
            }
        }
        .padding(.top, 10)
    }

    private func metadataField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.muted)
            content()
        }
    }
}
