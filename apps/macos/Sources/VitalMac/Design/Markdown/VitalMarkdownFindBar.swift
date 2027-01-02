import AppKit
import SwiftUI

/// Pure & bus-posting helpers for in-document Find & Replace inside `VitalMarkdownEditor`.
enum VitalMarkdownFindActions {
    static func wrappedMatchIndex(current: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (current + delta + count) % count
    }

    static func clampedFindResults(
        userInfo: [AnyHashable: Any]?,
        currentIndex: Int
    ) -> (count: Int, index: Int)? {
        guard let count = userInfo?["count"] as? Int else { return nil }
        if count == 0 {
            return (0, 0)
        }
        if let reportedIndex = userInfo?["currentIndex"] as? Int {
            return (count, min(max(reportedIndex, 0), count - 1))
        }
        return (count, min(max(currentIndex, 0), count - 1))
    }

    @MainActor
    static func postFindQuery(query: String, index: Int, on scope: VitalMarkdownBusScope) {
        scope.post(
            scope.bus.findQuery,
            userInfo: ["query": query, "currentIndex": max(0, index)]
        )
    }

    @MainActor
    static func postClearHighlights(on scope: VitalMarkdownBusScope) {
        scope.post(scope.bus.findClearHighlights)
    }

    @MainActor
    static func postReplaceCurrent(
        query: String,
        replacement: String,
        index: Int,
        on scope: VitalMarkdownBusScope
    ) {
        scope.post(
            scope.bus.replaceCurrent,
            userInfo: [
                "query": query,
                "replacement": replacement,
                "currentIndex": index,
            ]
        )
    }

    @MainActor
    static func postReplaceAll(
        query: String,
        replacement: String,
        on scope: VitalMarkdownBusScope
    ) {
        scope.post(
            scope.bus.replaceAll,
            userInfo: [
                "query": query,
                "replacement": replacement,
            ]
        )
    }

    @MainActor
    static func selectAllInActiveFieldEditor() {
        if let fieldEditor = NSApp?.keyWindow?.firstResponder as? NSTextView,
           fieldEditor.isFieldEditor {
            fieldEditor.selectAll(nil)
        }
    }
}

/// Extracted in-document Find & Replace bar for `VitalMarkdownEditor`.
struct VitalMarkdownFindBar: View {
    @Binding var showReplaceRow: Bool
    @Binding var findText: String
    @Binding var replaceText: String
    let findMatchCount: Int
    let findCurrentIndex: Int
    var findFieldFocused: FocusState<Bool>.Binding
    var replaceFieldFocused: FocusState<Bool>.Binding
    let scopeId: UUID
    let onQueryChanged: @MainActor () -> Void
    let onStepMatch: @MainActor (Int) -> Void
    let onReplaceCurrent: @MainActor () -> Void
    let onReplaceAll: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    let next = !showReplaceRow
                    withAnimation(.easeInOut(duration: 0.12)) {
                        showReplaceRow = next
                    }
                    if !next {
                        replaceFieldFocused.wrappedValue = false
                        VitalMarkdownEditorRegistry.setReplaceFieldFocused(false, scopeId: scopeId)
                    }
                } label: {
                    Image(systemName: showReplaceRow ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(showReplaceRow ? Theme.accent : Theme.muted)
                        .frame(width: 18, height: 22)
                        .vitalHover(cornerRadius: 5, active: showReplaceRow)
                }
                .buttonStyle(.plain)
                .help(showReplaceRow ? "收起替换" : "展开替换")

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                    TextField("查找…", text: $findText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink)
                        .focused(findFieldFocused)
                        .onChange(of: findText) { _, _ in
                            onQueryChanged()
                        }
                        .onSubmit {
                            onStepMatch(1)
                        }
                        .onExitCommand {
                            onClose()
                        }
                    if !findText.isEmpty {
                        Button {
                            findText = ""
                            onQueryChanged()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(findFieldFocused.wrappedValue ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
                )

                Text(findMatchCount > 0 ? "\(findCurrentIndex + 1)/\(findMatchCount)" : "0")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(findMatchCount > 0 ? Theme.muted : Theme.tertiary)
                    .frame(minWidth: 28, alignment: .trailing)

                Button {
                    onStepMatch(-1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(findMatchCount > 0 ? Theme.ink : Theme.tertiary)
                        .frame(width: 22, height: 22)
                        .vitalHover(cornerRadius: 5)
                }
                .buttonStyle(.plain)
                .disabled(findMatchCount == 0)
                .help("上一个匹配")

                Button {
                    onStepMatch(1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(findMatchCount > 0 ? Theme.ink : Theme.tertiary)
                        .frame(width: 22, height: 22)
                        .vitalHover(cornerRadius: 5)
                }
                .buttonStyle(.plain)
                .disabled(findMatchCount == 0)
                .help("下一个匹配")

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 22, height: 22)
                        .vitalHover(cornerRadius: 5)
                }
                .buttonStyle(.plain)
                .help("关闭查找 (Esc)")
            }

            if showReplaceRow {
                HStack(spacing: 6) {
                    Color.clear.frame(width: 18, height: 1)

                    TextField("替换为…", text: $replaceText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink)
                        .focused(replaceFieldFocused)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(replaceFieldFocused.wrappedValue ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
                        )
                        .onSubmit {
                            onReplaceCurrent()
                        }
                        .onExitCommand {
                            onClose()
                        }

                    Button("替换") {
                        onReplaceCurrent()
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(findText.isEmpty || findMatchCount == 0)

                    Button("全部") {
                        onReplaceAll()
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(findText.isEmpty || findMatchCount == 0)
                }
            }
        }
    }
}
