import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct InboxView: View {
    @ObservedObject var store: VitalStore
    @State private var fontSize: CGFloat = 14.5
    @State private var isDropTargeted: Bool = false

    private var selectedItem: InboxItem? {
        guard let id = store.selectedInboxId else { return nil }
        return store.inboxItems.first(where: { $0.id == id })
    }

    var body: some View {
        HStack(spacing: 0) {
            inboxListColumn
                .frame(minWidth: 300, maxWidth: 380)
                .background(Theme.canvas)

            Divider().overlay(Theme.hairline)

            inboxReaderColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surface)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .background(Theme.accent.opacity(0.06))
                    .overlay(
                        Text("松手即可保存到 Vital 收集箱")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(14)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                    )
                    .padding(12)
            }
        }
        .onDrop(of: [.fileURL, .url, .utf8PlainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
            return true
        }
    }

    private var inboxListColumn: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("收集箱")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Button {
                        store.quickCreateInitialText = ""
                        store.showQuickCreateInbox = true
                    } label: {
                        Label("收集", systemImage: "plus")
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(InboxFilterStatus.allCases) { status in
                            let active = store.inboxFilter == status
                            Button(status.label) {
                                store.inboxFilter = status
                                Task { await store.loadInbox(reset: true) }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Theme.accent : Theme.muted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(active ? Theme.selected : Theme.surface, in: Capsule())
                        }
                    }
                }
            }
            .padding(14)

            Divider().overlay(Theme.hairline)

            if store.loadingInbox && store.inboxItems.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if store.inboxItems.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 28))
                        .foregroundStyle(Theme.tertiary)
                    Text("这里还没有收集条目")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.muted)
                    Text("按 ⌘⇧N 或直接拖入文本 / 链接")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(store.inboxItems) { item in
                            inboxRow(item)
                        }
                        if store.inboxNextCursor != nil {
                            Button {
                                Task { await store.loadInbox(reset: false) }
                            } label: {
                                if store.loadingInbox {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("加载下一页")
                                }
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                            .padding(.vertical, 10)
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    private func inboxRow(_ item: InboxItem) -> some View {
        let active = store.selectedInboxId == item.id
        return Button {
            Task { await store.selectInboxItem(item.id) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    if item.status == "unread" {
                        Circle()
                            .fill(Theme.accent)
                            .frame(width: 6, height: 6)
                            .padding(.top, 5)
                    }
                    Text(item.title)
                        .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                if let excerpt = item.excerpt, !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                HStack(spacing: 8) {
                    if let site = item.siteName, !site.isEmpty {
                        Text(site)
                            .lineLimit(1)
                    }
                    if let dt = VitalDate.parseISO(item.capturedAt) {
                        Text(VitalDate.shortDate(dt))
                    }
                    Spacer()
                    Text(statusBadgeText(item.status))
                        .foregroundStyle(item.status == "converted" ? Theme.accent : Theme.tertiary)
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? Theme.selected : Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(active ? Theme.accent.opacity(0.35) : Theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var inboxReaderColumn: some View {
        if let item = selectedItem {
            VStack(spacing: 0) {
                // Reader toolbar
                HStack(spacing: 8) {
                    Button(item.status == "later" ? "移回未读" : "稍后读") {
                        Task { await store.updateInboxStatus(item, status: item.status == "later" ? "unread" : "later") }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button(item.status == "archived" ? "取消归档" : "归档") {
                        Task { await store.updateInboxStatus(item, status: item.status == "archived" ? "unread" : "archived") }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button {
                        Task { await store.convertInboxToTask(item) }
                    } label: {
                        Label("转为待办", systemImage: "checklist")
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))

                    if let rawURL = item.originalUrl, let safe = VitalProtocol.externalSafeURL(rawURL) {
                        Button {
                            NSWorkspace.shared.open(safe)
                        } label: {
                            Label("原文", systemImage: "safari")
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    }

                    Spacer()

                    HStack(spacing: 4) {
                        Button("A-") { fontSize = max(12, fontSize - 1) }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        Button("A+") { fontSize = min(20, fontSize + 1) }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    }

                    Button("删除") {
                        Task { await store.deleteInboxItem(item) }
                    }
                    .buttonStyle(VitalDangerButtonStyle(compact: true))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

                Divider().overlay(Theme.hairline)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(item.title)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)

                        HStack(spacing: 12) {
                            if let site = item.siteName, !site.isEmpty {
                                Label(site, systemImage: "globe")
                            }
                            if let byline = item.byline, !byline.isEmpty {
                                Label(byline, systemImage: "person")
                            }
                            if let dt = VitalDate.parseISO(item.capturedAt) {
                                Label(VitalDate.shortDateTime(dt), systemImage: "clock")
                            }
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)

                        Divider().overlay(Theme.hairline)

                        if store.loadingInboxBody {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在加载正文…")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.muted)
                            }
                            .padding(.vertical, 16)
                        } else {
                            let body = store.selectedInboxMarkdown.isEmpty
                                ? (item.extractedText ?? item.excerpt ?? "暂无正文内容。")
                                : store.selectedInboxMarkdown
                            MarkdownDocumentView(markdown: body, fontSize: fontSize)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 760, alignment: .leading)
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 30))
                    .foregroundStyle(Theme.tertiary)
                Text("选择一条收集查看正文")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func statusBadgeText(_ status: String) -> String {
        switch status {
        case "unread": return "未读"
        case "later": return "稍后读"
        case "archived": return "已归档"
        case "converted": return "已转待办"
        default: return status
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        Task { @MainActor in
                            if url.isFileURL {
                                store.handleSystemServiceCapture(text: nil, fileURLs: [url])
                            } else {
                                await store.captureInbox(title: "", url: url.absoluteString, markdown: nil)
                            }
                        }
                    } else if let url = item as? URL {
                        Task { @MainActor in
                            if url.isFileURL {
                                store.handleSystemServiceCapture(text: nil, fileURLs: [url])
                            } else {
                                await store.captureInbox(title: "", url: url.absoluteString, markdown: nil)
                            }
                        }
                    }
                }
                return
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.utf8PlainText.identifier, options: nil) { item, _ in
                    if let str = item as? String {
                        Task { @MainActor in
                            store.handleSystemServiceCapture(text: str, fileURLs: [])
                        }
                    } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                        Task { @MainActor in
                            store.handleSystemServiceCapture(text: str, fileURLs: [])
                        }
                    }
                }
                return
            }
        }
    }
}
