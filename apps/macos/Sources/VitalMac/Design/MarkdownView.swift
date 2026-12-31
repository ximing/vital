import AppKit
import SwiftUI

/// Lightweight native Markdown block renderer for Inbox reader & Report previews.
/// Supports `[[task:<uuid>]]` / `[[inbox:<uuid>]]` entity chips and remote image cards.
struct MarkdownDocumentView: View {
    let markdown: String
    var fontSize: CGFloat = 14.5
    var embeds: ReportEmbeds? = nil
    var onOpenEntity: ((String, String) -> Void)? = nil

    private struct Block: Identifiable {
        enum Kind {
            case heading(Int, String)
            case quote(String)
            case bullet(String)
            case code(String)
            case image(alt: String, url: String)
            case entity(kind: String, id: String)
            case paragraph(String)
            case divider
        }
        let id: Int
        let kind: Kind
    }

    private static let entityLineRegex = try? NSRegularExpression(
        pattern: #"^\[\[(task|inbox):([0-9a-fA-F-]{36})\]\]$"#,
        options: []
    )

    private static let imageLineRegex = try? NSRegularExpression(
        pattern: #"^!\[([^\]]*)\]\((https?://[^)\s]+)\)$"#,
        options: []
    )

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
            if let entityMatch = Self.matchEntityLine(trimmed) {
                result.append(Block(id: blockId, kind: .entity(kind: entityMatch.0, id: entityMatch.1)))
                blockId += 1
                idx += 1
                continue
            }
            if let imgMatch = Self.matchImageLine(trimmed) {
                result.append(Block(id: blockId, kind: .image(alt: imgMatch.0, url: imgMatch.1)))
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
                if next.isEmpty || next.hasPrefix("#") || next.hasPrefix("```") || next.hasPrefix("> ")
                    || next.hasPrefix("- ") || next.hasPrefix("* ") || next == "---"
                    || Self.matchEntityLine(next) != nil || Self.matchImageLine(next) != nil {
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

    private static func matchEntityLine(_ line: String) -> (String, String)? {
        guard let re = entityLineRegex else { return nil }
        let ns = line as NSString
        guard let match = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else { return nil }
        return (ns.substring(with: match.range(at: 1)).lowercased(), ns.substring(with: match.range(at: 2)).lowercased())
    }

    private static func matchImageLine(_ line: String) -> (String, String)? {
        guard let re = imageLineRegex else { return nil }
        let ns = line as NSString
        guard let match = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else { return nil }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)))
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
                case .entity(let kind, let id):
                    entityChip(kind: kind, id: id)
                case .image(let alt, let urlStr):
                    if let url = VitalProtocol.externalSafeURL(urlStr) {
                        VStack(alignment: .leading, spacing: 4) {
                            AsyncImage(url: url) { phase in
                                switch phase {
                                case .success(let image):
                                    image
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxWidth: 560, maxHeight: 360)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                case .failure:
                                    Label(alt.isEmpty ? "图片加载失败" : alt, systemImage: "photo")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.muted)
                                        .padding(10)
                                        .background(Theme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                                default:
                                    ProgressView().controlSize(.small).padding(12)
                                }
                            }
                            if !alt.isEmpty {
                                Text(alt)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.tertiary)
                            }
                        }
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

    @ViewBuilder
    private func entityChip(kind: String, id: String) -> some View {
        let resolvedTitle: String = {
            if kind == "task", let t = embeds?.tasks[id] { return t.title }
            if kind == "inbox", let i = embeds?.inbox[id] { return i.title }
            return "\(kind == "task" ? "任务" : "收集") #\(id.prefix(8))"
        }()
        let icon: String = {
            if kind == "task" {
                let done = embeds?.tasks[id]?.status == .done
                return done ? "checkmark.circle.fill" : "circle"
            }
            return "doc.text"
        }()

        Button {
            onOpenEntity?(kind, id)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.accent)
                Text(resolvedTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(kind == "task" ? "待办引用" : "收集引用")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.selected.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.accent.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(.plain)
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
