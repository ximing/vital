import AppKit
import SwiftUI

/// Bounded in-memory image cache for Inbox reader & attachment galleries (auto-purged when window closes).
@MainActor
final class RemoteImageCache {
    static let shared = RemoteImageCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 80
        c.totalCostLimit = 32 * 1024 * 1024
        return c
    }()

    func image(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: NSImage, for key: String, byteCost: Int) {
        cache.setObject(image, forKey: key as NSString, cost: max(1, byteCost))
    }

    func clear() {
        cache.removeAllObjects()
    }
}

/// Cached remote image view that validates URL safety, reuses `RemoteImageCache`,
/// and refreshes expired signed S3 URLs via `resolveRefreshURL` when available.
struct CachedRemoteImageView: View {
    let urlString: String?
    let attachmentId: String?
    let altText: String
    var maxWidth: CGFloat = 560
    var maxHeight: CGFloat = 360
    var resolveRefreshURL: ((String) async -> URL?)? = nil

    @State private var image: NSImage?
    @State private var failed: Bool = false
    @State private var loading: Bool = false

    private var cacheKey: String {
        if let attachmentId, !attachmentId.isEmpty { return "att:\(attachmentId)" }
        return urlString ?? ""
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if failed {
                Label(altText.isEmpty ? "图片加载失败" : altText, systemImage: "photo")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .padding(10)
                    .background(Theme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
            } else {
                ProgressView().controlSize(.small).padding(12)
            }
        }
        .task(id: cacheKey) {
            await loadImage()
        }
    }

    private func loadImage() async {
        guard !cacheKey.isEmpty else {
            failed = true
            return
        }
        if let cached = RemoteImageCache.shared.image(for: cacheKey) {
            self.image = cached
            self.failed = false
            return
        }
        loading = true
        failed = false
        defer { loading = false }

        if let urlStr = urlString, let url = VitalProtocol.externalSafeURL(urlStr) {
            if await fetchAndCache(url: url) { return }
        }
        if let attachmentId, let resolver = resolveRefreshURL, let freshURL = await resolver(attachmentId) {
            if await fetchAndCache(url: freshURL) { return }
        }
        failed = true
    }

    private func fetchAndCache(url: URL) async -> Bool {
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let decoded = NSImage(data: data) else {
                return false
            }
            RemoteImageCache.shared.store(decoded, for: cacheKey, byteCost: data.count)
            self.image = decoded
            return true
        } catch {
            return false
        }
    }
}

/// Lightweight native Markdown block renderer for Inbox reader & Report previews.
/// Supports standalone & inline `[[task:<uuid>]]` / `[[inbox:<uuid>]]` entity chips,
/// remote `https://` images, and Vital rehosted `/api/v1/uploads/<uuid>` images.
struct MarkdownDocumentView: View {
    let markdown: String
    var fontSize: CGFloat = 14.5
    var embeds: ReportEmbeds? = nil
    var assets: [InboxAsset]? = nil
    var resolveUploadURL: ((String) async -> URL?)? = nil
    var onOpenEntity: ((String, String) -> Void)? = nil

    private struct Block: Identifiable {
        enum Kind {
            case heading(Int, String)
            case quote(String)
            case bullet(String)
            case code(String)
            case image(alt: String, url: String?, attachmentId: String?)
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

    private static let entityInlineRegex = try? NSRegularExpression(
        pattern: #"\[\[(task|inbox):([0-9a-fA-F-]{36})\]\]"#,
        options: []
    )

    private static let imageLineRegex = try? NSRegularExpression(
        pattern: #"^!\[([^\]]*)\]\(((?:https?://|/api/v1/uploads/)[^)\s]+)\)$"#,
        options: []
    )

    private static let uploadPathRegex = try? NSRegularExpression(
        pattern: #"^/api/v1/uploads/([0-9a-fA-F-]{36})$"#,
        options: []
    )

    private static func parseBlocks(from markdown: String) -> [Block] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var result: [Block] = []
        var idx = 0
        var blockId = 0

        func appendInlineEntities(in text: String) {
            for (kind, id) in extractInlineEntities(text) {
                result.append(Block(id: blockId, kind: .entity(kind: kind, id: id)))
                blockId += 1
            }
        }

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
            if let entityMatch = matchEntityLine(trimmed) {
                result.append(Block(id: blockId, kind: .entity(kind: entityMatch.0, id: entityMatch.1)))
                blockId += 1
                idx += 1
                continue
            }
            if let imgMatch = matchImageLine(trimmed) {
                let attId = extractUploadAttachmentId(imgMatch.1)
                result.append(Block(id: blockId, kind: .image(alt: imgMatch.0, url: attId == nil ? imgMatch.1 : nil, attachmentId: attId)))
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
                let raw = String(trimmed.dropFirst(2))
                let cleaned = stripInlineEntityTokens(raw)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .quote(cleaned)))
                    blockId += 1
                }
                appendInlineEntities(in: raw)
                idx += 1; continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let raw = String(trimmed.dropFirst(2))
                let cleaned = stripInlineEntityTokens(raw)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .bullet(cleaned)))
                    blockId += 1
                }
                appendInlineEntities(in: raw)
                idx += 1; continue
            }

            var para: [String] = [line]
            idx += 1
            while idx < lines.count {
                let next = lines[idx].trimmingCharacters(in: .whitespaces)
                if next.isEmpty || next.hasPrefix("#") || next.hasPrefix("```") || next.hasPrefix("> ")
                    || next.hasPrefix("- ") || next.hasPrefix("* ") || next == "---"
                    || matchEntityLine(next) != nil || matchImageLine(next) != nil {
                    break
                }
                para.append(lines[idx])
                idx += 1
            }
            let joined = para.joined(separator: "\n")
            let cleaned = stripInlineEntityTokens(joined)
            if !cleaned.isEmpty {
                result.append(Block(id: blockId, kind: .paragraph(cleaned)))
                blockId += 1
            }
            appendInlineEntities(in: joined)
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

    private static func extractInlineEntities(_ text: String) -> [(String, String)] {
        guard let re = entityInlineRegex else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges == 3 else { return nil }
            return (ns.substring(with: m.range(at: 1)).lowercased(), ns.substring(with: m.range(at: 2)).lowercased())
        }
    }

    private static func stripInlineEntityTokens(_ text: String) -> String {
        guard let re = entityInlineRegex else { return text }
        let ns = text as NSString
        let replaced = re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        return replaced.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matchImageLine(_ line: String) -> (String, String)? {
        guard let re = imageLineRegex else { return nil }
        let ns = line as NSString
        guard let match = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else { return nil }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)))
    }

    private static func extractUploadAttachmentId(_ rawPath: String) -> String? {
        guard let re = uploadPathRegex else { return nil }
        let ns = rawPath as NSString
        guard let match = re.firstMatch(in: rawPath, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 2 else { return nil }
        return ns.substring(with: match.range(at: 1)).lowercased()
    }

    private func resolvedAssetURLString(attachmentId: String?) -> String? {
        guard let attachmentId, let assets else { return nil }
        return assets.first(where: { $0.attachmentId.lowercased() == attachmentId })?.url
    }

    var body: some View {
        let parsedBlocks = Self.parseBlocks(from: markdown)
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(parsedBlocks) { block in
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
                case .image(let alt, let directURL, let attId):
                    let urlStr = directURL ?? resolvedAssetURLString(attachmentId: attId)
                    VStack(alignment: .leading, spacing: 4) {
                        CachedRemoteImageView(
                            urlString: urlStr,
                            attachmentId: attId,
                            altText: alt,
                            resolveRefreshURL: resolveUploadURL
                        )
                        if !alt.isEmpty {
                            Text(alt)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.tertiary)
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
