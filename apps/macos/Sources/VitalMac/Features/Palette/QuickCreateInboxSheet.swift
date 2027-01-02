import AppKit
import SwiftUI

/// `⌘⇧N` Quick Create Inbox modal (also invoked by macOS System Right-Click Service "发送到 Vital").
struct QuickCreateInboxSheet: View {
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var url: String = ""
    @State private var bodyText: String = ""
    @State private var pendingAttachments: [InboxMedia] = []
    @State private var saving: Bool = false
    @State private var submitTask: Task<Void, Never>?
    @FocusState private var urlFocused: Bool

    private func hydrateFromStore() {
        if !store.quickCreatePendingMedia.isEmpty {
            let incoming = store.quickCreatePendingMedia
            store.quickCreatePendingMedia = []
            var rejected = 0
            for media in incoming {
                if InboxMedia.canAppend(media, to: pendingAttachments) {
                    pendingAttachments.append(media)
                } else {
                    rejected += 1
                }
            }
            if rejected > 0 { store.showToast("已跳过 \(rejected) 个超限附件", isError: true) }
            if title.isEmpty, let first = pendingAttachments.first {
                title = first.filename
            }
        }
        let initial = store.quickCreateInitialText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !initial.isEmpty {
            if VitalStore.normalizedWebURL(initial) != nil, !initial.contains("\n"), !initial.contains(" ") {
                url = initial
            } else {
                bodyText = initial
                if title.isEmpty {
                    title = String(initial.split(separator: "\n").first?.prefix(60) ?? "剪贴收集")
                }
            }
            store.quickCreateInitialText = ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("快速收集")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.ink)

            TextField("链接 URL（可选，填链接可自动抓取网页正文）", text: $url)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink)
                .focused($urlFocused)
                .padding(.horizontal, 10)
                .frame(height: 31)
                .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(urlFocused ? Theme.accent.opacity(0.55) : .clear, lineWidth: 1.25)
                )
                .onSubmit { submit() }

            VitalTextField(placeholder: "标题（若已填链接可留空自动提取）", text: $title) {
                submit()
            }

            if !pendingAttachments.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(pendingAttachments.enumerated()), id: \.offset) { idx, att in
                        HStack(spacing: 8) {
                            Image(systemName: att.mime.hasPrefix("image/") ? "photo" : "paperclip")
                                .foregroundStyle(Theme.accent)
                            Text("\(att.filename)（\(ByteCountFormatter.string(fromByteCount: Int64(att.byteCount), countStyle: .file))）")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer()
                            Button("移除") {
                                if idx < pendingAttachments.count {
                                    pendingAttachments.remove(at: idx)
                                }
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        }
                        .padding(8)
                        .background(Theme.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            NativeTextEditor(
                text: $bodyText,
                fontSize: 13.5,
                placeholder: "随手粘贴摘录、灵感或 Markdown 正文…（⌘↵ 保存）",
                onCommit: { submit() }
            )
            .frame(height: 140)
            .padding(6)
            .vitalSubtleSurface(cornerRadius: 10)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button {
                    submit()
                } label: {
                    if saving { ProgressView().controlSize(.small).tint(Theme.onAccent) }
                    else { Text("存入收集箱 (⌘↵)") }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || (title.trimmingCharacters(in: .whitespaces).isEmpty && url.trimmingCharacters(in: .whitespaces).isEmpty && bodyText.trimmingCharacters(in: .whitespaces).isEmpty && pendingAttachments.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Theme.surface)
        .tint(Theme.accent)
        .onAppear {
            hydrateFromStore()
            DispatchQueue.main.async { urlFocused = true }
        }
        .onChange(of: store.quickCreateInitialText) { _, next in
            if !next.isEmpty { hydrateFromStore() }
        }
        .onChange(of: store.quickCreatePendingMedia.count) { _, count in
            if count > 0 { hydrateFromStore() }
        }
        .onDisappear {
            submitTask?.cancel()
            submitTask = nil
        }
    }

    private func submit() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard !saving else { return }
        let hasContent = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !pendingAttachments.isEmpty
        guard hasContent else { return }
        saving = true
        let gen = store.sessionGeneration
        submitTask?.cancel()
        submitTask = Task {
            defer { saving = false }
            guard store.sessionGeneration == gen else { return }
            let ok = await store.captureInbox(title: title, url: url, markdown: bodyText, attachments: pendingAttachments)
            if ok && !Task.isCancelled && store.sessionGeneration == gen {
                dismiss()
            }
        }
    }
}
