import SwiftUI

/// Lightweight native Markdown block renderer for Inbox reader & Report previews.
struct MarkdownDocumentView: View {
    let markdown: String
    var fontSize: CGFloat = 14.5

    private struct Block: Identifiable {
        enum Kind {
            case heading(Int, String)
            case quote(String)
            case bullet(String)
            case code(String)
            case paragraph(String)
            case divider
        }
        let id: Int
        let kind: Kind
    }

    private var blocks: [Block] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var result: [Block] = []
        var idx = 0
        var blockId = 0

        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                idx += 1
                continue
            }
            if trimmed.hasPrefix("```") {
                idx += 1
                var codeLines: [String] = []
                while idx < lines.count && !lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[idx])
                    idx += 1
                }
                if idx < lines.count { idx += 1 }
                result.append(Block(id: blockId, kind: .code(codeLines.joined(separator: "\n"))))
                blockId += 1
                continue
            }
            if trimmed == "---" || trimmed == "***" {
                result.append(Block(id: blockId, kind: .divider))
                blockId += 1
                idx += 1
                continue
            }
            if trimmed.hasPrefix("### ") {
                result.append(Block(id: blockId, kind: .heading(3, String(trimmed.dropFirst(4)))))
                blockId += 1; idx += 1; continue
            }
            if trimmed.hasPrefix("## ") {
                result.append(Block(id: blockId, kind: .heading(2, String(trimmed.dropFirst(3)))))
                blockId += 1; idx += 1; continue
            }
            if trimmed.hasPrefix("# ") {
                result.append(Block(id: blockId, kind: .heading(1, String(trimmed.dropFirst(2)))))
                blockId += 1; idx += 1; continue
            }
            if trimmed.hasPrefix("> ") {
                result.append(Block(id: blockId, kind: .quote(String(trimmed.dropFirst(2)))))
                blockId += 1; idx += 1; continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                result.append(Block(id: blockId, kind: .bullet(String(trimmed.dropFirst(2)))))
                blockId += 1; idx += 1; continue
            }

            var para: [String] = [line]
            idx += 1
            while idx < lines.count {
                let next = lines[idx].trimmingCharacters(in: .whitespaces)
                if next.isEmpty || next.hasPrefix("#") || next.hasPrefix("```") || next.hasPrefix("> ") || next.hasPrefix("- ") || next.hasPrefix("* ") || next == "---" {
                    break
                }
                para.append(lines[idx])
                idx += 1
            }
            result.append(Block(id: blockId, kind: .paragraph(para.joined(separator: "\n"))))
            blockId += 1
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block.kind {
                case .heading(let level, let text):
                    inlineText(text)
                        .font(.system(size: level == 1 ? fontSize + 6 : (level == 2 ? fontSize + 3.5 : fontSize + 1.5), weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .padding(.top, level == 1 ? 8 : 4)
                case .quote(let text):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Theme.accent.opacity(0.6))
                            .frame(width: 3)
                        inlineText(text)
                            .font(.system(size: fontSize))
                            .foregroundStyle(Theme.muted)
                            .lineSpacing(4)
                    }
                    .padding(.vertical, 2)
                case .bullet(let text):
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(.system(size: fontSize, weight: .bold))
                            .foregroundStyle(Theme.accent)
                        inlineText(text)
                            .font(.system(size: fontSize))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4.5)
                    }
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: max(12, fontSize - 1.5), design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                            .padding(12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                case .divider:
                    Divider().overlay(Theme.hairline).padding(.vertical, 4)
                case .paragraph(let text):
                    inlineText(text)
                        .font(.system(size: fontSize))
                        .foregroundStyle(Theme.ink)
                        .lineSpacing(5)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inlineText(_ raw: String) -> Text {
        if let attr = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attr)
        }
        return Text(raw)
    }
}

struct ToastBanner: Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
    let actionLabel: String?
    let onAction: (() -> Void)?

    static func == (lhs: ToastBanner, rhs: ToastBanner) -> Bool {
        lhs.id == rhs.id
    }
}

struct ToastBannerView: View {
    let toast: ToastBanner
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? Theme.danger : Theme.accent)
            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            if let label = toast.actionLabel, let action = toast.onAction {
                Button(label) {
                    action()
                    onDismiss()
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(toast.isError ? Theme.danger.opacity(0.4) : Theme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }
}
