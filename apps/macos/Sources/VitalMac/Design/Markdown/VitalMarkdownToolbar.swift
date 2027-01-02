import AppKit
import SwiftUI

/// Extracted Markdown formatting toolbar and link insertion popover for `VitalMarkdownEditor`.
struct VitalMarkdownToolbar: View {
    let busScope: VitalMarkdownBusScope
    let selection: VitalMarkdownSelectionState
    let isRawSourceMode: Bool
    let showSourceToggle: Bool
    let showFindBar: Bool
    @Binding var showLinkPopover: Bool
    let linkSelectedPreview: String
    let onOpenLinkPopover: @MainActor () -> Void
    let onCommitLink: @MainActor (String, String) -> Void
    let onToggleFindBar: @MainActor () -> Void
    let onSetRawSourceMode: @MainActor (Bool) -> Void

    private static let defaultTableMarkdown = "\n| 列 1 | 列 2 | 列 3 |\n| --- | --- | --- |\n|  |  |  |\n"

    var body: some View {
        HStack(spacing: 2) {
            if !isRawSourceMode {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 1) {
                        toolbarButton(label: "H2", active: selection.headingLevel == 2, help: "二级标题") {
                            busScope.post(busScope.bus.applyHeadingRequest, userInfo: ["level": 2])
                        }
                        toolbarButton(label: "H3", active: selection.headingLevel == 3, help: "三级标题") {
                            busScope.post(busScope.bus.applyHeadingRequest, userInfo: ["level": 3])
                        }
                        toolbarDivider
                        toolbarIcon("bold", active: selection.isBold, help: "加粗 (⌘B)") {
                            busScope.post(busScope.bus.applyBoldRequest)
                        }
                        toolbarIcon("italic", active: selection.isItalic, help: "斜体 (⌘I)") {
                            busScope.post(busScope.bus.applyItalicRequest)
                        }
                        toolbarIcon("strikethrough", active: selection.isStrikethrough, help: "删除线 (⇧⌘X)") {
                            busScope.post(busScope.bus.applyStrikethroughRequest)
                        }
                        toolbarIcon("chevron.left.forwardslash.chevron.right", active: selection.isInlineCode, help: "行内代码 (⌘E)") {
                            busScope.post(busScope.bus.applyInlineCodeRequest)
                        }
                        toolbarIcon("link", active: showLinkPopover, help: "插入链接 (⇧⌘K)") {
                            onOpenLinkPopover()
                        }
                        .popover(isPresented: $showLinkPopover, arrowEdge: .bottom) {
                            VitalMarkdownLinkPopover(
                                selectedPreview: linkSelectedPreview,
                                onCancel: { showLinkPopover = false },
                                onCommit: onCommitLink
                            )
                        }
                        toolbarDivider
                        toolbarIcon("list.bullet", active: selection.isUnorderedList, help: "无序列表") {
                            busScope.post(busScope.bus.applyUnorderedListRequest)
                        }
                        toolbarIcon("list.number", active: selection.isOrderedList, help: "有序列表") {
                            busScope.post(busScope.bus.applyOrderedListRequest)
                        }
                        toolbarIcon("checklist", active: selection.isTaskList, help: "任务列表") {
                            busScope.post(busScope.bus.applyTaskListRequest)
                        }
                        toolbarIcon("text.quote", active: selection.isBlockquote, help: "引用") {
                            busScope.post(busScope.bus.applyBlockquoteRequest)
                        }
                        toolbarIcon("curlybraces.square", help: "代码块") {
                            busScope.post(busScope.bus.applyCodeBlockRequest)
                        }
                        toolbarIcon("tablecells", help: "插入 3×3 表格") {
                            busScope.post(
                                busScope.bus.applyInsertTextRequest,
                                userInfo: ["text": Self.defaultTableMarkdown]
                            )
                        }
                        toolbarIcon("minus", help: "分割线") {
                            busScope.post(busScope.bus.applyHorizontalRuleRequest)
                        }
                    }
                    .padding(.trailing, 12)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .mask(
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(
                            colors: [.black, .black.opacity(0.0)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 14)
                    }
                )
            } else {
                Text("纯 Markdown 源码模式")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.leading, 4)
            }

            Spacer(minLength: 4)

            if busScope.activeUploads > 0 {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Theme.accent)
                    Text("上传中")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
                .padding(.trailing, 4)
            }

            toolbarIcon("magnifyingglass", active: showFindBar, help: "查找与替换 (⌘F)") {
                onToggleFindBar()
            }

            if showSourceToggle {
                HStack(spacing: 2) {
                    modeChip(title: "实时", selected: !isRawSourceMode) {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp?.keyWindow?.makeFirstResponder(nil)
                        onSetRawSourceMode(false)
                    }
                    modeChip(title: "源码", selected: isRawSourceMode) {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp?.keyWindow?.makeFirstResponder(nil)
                        onSetRawSourceMode(true)
                    }
                }
                .padding(2)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            }
        }
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Theme.lineSubtle)
            .frame(width: 1, height: 11)
            .padding(.horizontal, 3)
    }

    private func toolbarButton(label: String, active: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: active ? .bold : .semibold, design: .rounded))
                .foregroundStyle(active ? Theme.accent : Theme.muted)
                .padding(.horizontal, 4)
                .frame(minWidth: 24, minHeight: 22, maxHeight: 22)
                .vitalHover(cornerRadius: 5, active: active)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func toolbarIcon(_ systemName: String, active: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: active ? .bold : .medium))
                .foregroundStyle(active ? Theme.accent : Theme.muted)
                .frame(width: 22, height: 22)
                .vitalHover(cornerRadius: 5, active: active)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func modeChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Theme.accent : Theme.muted)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .vitalHover(cornerRadius: 4.5, active: selected)
        }
        .buttonStyle(.plain)
        .help("切换模式会清空当前文档撤销记录")
    }
}

private struct VitalMarkdownLinkPopover: View {
    let selectedPreview: String
    let onCancel: @MainActor () -> Void
    let onCommit: @MainActor (String, String) -> Void

    @State private var linkURLInput: String = ""
    @State private var linkTitleInput: String = ""
    @FocusState private var linkFieldFocused: Bool
    @FocusState private var linkTitleFieldFocused: Bool

    private func commit() {
        guard let normalizedURL = VitalMarkdownEditor.normalizedLinkURL(linkURLInput) else { return }
        let sanitizedTitle = VitalMarkdownEditor.sanitizedMarkdownLabel(linkTitleInput)
        onCommit(normalizedURL, sanitizedTitle)
    }

    var body: some View {
        let trimmedURL = linkURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let validNormalizedURL = VitalMarkdownEditor.normalizedLinkURL(linkURLInput)
        let showInvalidHint = !trimmedURL.isEmpty && validNormalizedURL == nil

        VStack(alignment: .leading, spacing: 8) {
            Text("插入链接")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.muted)

            if !selectedPreview.isEmpty {
                Text("已选文本：\(selectedPreview)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .frame(maxWidth: 260, alignment: .leading)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                TextField("链接地址（如 https://… 或 github.com/…）", text: $linkURLInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(width: 260)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                showInvalidHint ? Theme.danger.opacity(0.6) : (linkFieldFocused ? Theme.accent.opacity(0.45) : .clear),
                                lineWidth: 1
                            )
                    )
                    .focused($linkFieldFocused)
                    .onSubmit { commit() }
                    .onExitCommand { onCancel() }

                TextField("显示文字（可选，留空保留已选文本）", text: $linkTitleInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(width: 260)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(linkTitleFieldFocused ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
                    )
                    .focused($linkTitleFieldFocused)
                    .onSubmit { commit() }
                    .onExitCommand { onCancel() }
            }

            HStack(spacing: 8) {
                if showInvalidHint {
                    Text("请输入有效的链接地址")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.danger)
                }
                Spacer(minLength: 4)
                Button("取消") {
                    onCancel()
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                Button("插入") {
                    commit()
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .disabled(validNormalizedURL == nil)
            }
        }
        .padding(12)
        .background(Theme.surface)
        .tint(Theme.accent)
        .onAppear {
            DispatchQueue.main.async {
                linkFieldFocused = true
            }
        }
    }
}
