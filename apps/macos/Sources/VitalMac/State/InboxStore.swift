import Foundation
import Observation

struct PendingInboxUpload: Sendable {
    let itemId: String
    let media: InboxMedia
}

/// Independently-observable inbox collection, reader/editor body, attachments, drafts, and capture store.
@MainActor
@Observable
final class InboxStore {
    @ObservationIgnored private let context: SessionContext

    // MARK: - Observed Inbox State

    var inboxFilter: InboxFilterStatus = .unread
    var inboxTagFilter: String? = nil
    var inboxItems: [InboxItem] = [] {
        didSet {
            if oldValue != inboxItems {
                inboxItemsRevision &+= 1
            }
        }
    }
    @ObservationIgnored private(set) var inboxItemsRevision: Int = 0
    var inboxNextCursor: String? = nil
    var loadingInbox: Bool = false
    var loadingMoreInbox: Bool = false
    var selectedInboxId: String? = nil
    var selectedInboxDetail: InboxItem? = nil
    var selectedInboxMarkdown: String = ""
    var loadedInboxBodyId: String? = nil
    var activeEditedInboxId: String? = nil
    var inboxRemoteUpdatedIds: Set<String> = []
    var loadingInboxBody: Bool = false
    var uploadingInboxAsset: Bool = false
    private(set) var inboxDraftIds: Set<String> = []

    var selectedInboxBodyDegraded: Bool {
        selectedInboxId != nil && loadedInboxBodyId != selectedInboxId && !loadingInboxBody
    }

    var inboxEditorDirty: Bool {
        !inboxDraftIds.isEmpty
    }

    // MARK: - Non-Observed Trackers

    @ObservationIgnored private var inboxListGeneration: Int = 0
    @ObservationIgnored private var inboxDetailGeneration: Int = 0
    @ObservationIgnored private var deepLinkGeneration: Int = 0
    @ObservationIgnored private var uploadingInboxAssetGen: Int? = nil
    @ObservationIgnored var inboxTrimmedOnClose: Bool = false
    @ObservationIgnored private(set) var pendingInboxUploads: [PendingInboxUpload] = []
    @ObservationIgnored private var savingInboxEdits: Set<String> = []

    // MARK: - Cross-Store Hooks

    @ObservationIgnored var isInboxSectionActive: (() -> Bool)?
    @ObservationIgnored var defaultInboxListUUID: (() -> String?)?
    @ObservationIgnored var readQuickCreatePendingMedia: (() -> [InboxMedia])?
    @ObservationIgnored var onSetQuickCreateInput: ((String?, [InboxMedia]) -> Void)?
    @ObservationIgnored var onPresentQuickCreateInbox: (() -> Void)?
    @ObservationIgnored var onNavigateToInbox: (() -> Void)?
    @ObservationIgnored var onAdjustInboxPending: ((Int) -> Void)?
    @ObservationIgnored var onTaskCreated: ((VitalTask) -> Void)?
    @ObservationIgnored var onRefreshTaskCounts: (() async -> Void)?
    @ObservationIgnored var onSyncResolvedEntityTitle: ((String, String, String, ReportInboxEmbed?) -> Void)?
    @ObservationIgnored var onRemoveResolvedEntityTitle: ((String, String, Bool) -> Void)?

    init(context: SessionContext) {
        self.context = context
    }

    // MARK: - Account Draft Loading & Lookup

    func loadDraftIds(for session: StoredSession) {
        inboxDraftIds = Set(context.accountStore.loadInboxDrafts(origin: session.origin, userId: session.user.id).keys)
    }

    func cachedInboxItem(id: String) -> InboxItem? {
        if let det = selectedInboxDetail, det.id == id {
            return det
        }
        return inboxItems.first(where: { $0.id == id })
    }

    // MARK: - Listing & Selection

    func refreshInbox(silentError: Bool = false) async {
        await loadInbox(reset: true, silentError: silentError)
    }

    func loadMoreInbox(silentError: Bool = false) async {
        await loadInbox(reset: false, silentError: silentError)
    }

    func loadInbox(reset: Bool, silentError: Bool = false) async {
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
        inboxListGeneration += 1
        let lGen = inboxListGeneration
        if reset { inboxNextCursor = nil }
        loadingInbox = true
        if !reset { loadingMoreInbox = true }
        defer {
            if inboxListGeneration == lGen {
                loadingInbox = false
                loadingMoreInbox = false
            }
        }
        do {
            let col = try await api.listInbox(
                status: inboxFilter.queryValue,
                tagId: inboxTagFilter,
                cursor: reset ? nil : inboxNextCursor,
                limit: 50
            )
            guard context.isCurrentSession(sGen), inboxListGeneration == lGen else { return }
            if reset {
                inboxItems = col.items.map(\.listSummary)
                inboxTrimmedOnClose = false
            } else {
                let existing = Set(inboxItems.map(\.id))
                inboxItems.append(contentsOf: col.items.filter { !existing.contains($0.id) }.map(\.listSummary))
            }
            inboxNextCursor = col.nextCursor
            if selectedInboxId == nil || !inboxItems.contains(where: { $0.id == selectedInboxId }) {
                if let first = inboxItems.first {
                    await selectInboxItem(first.id)
                } else {
                    selectedInboxId = nil
                    selectedInboxDetail = nil
                    selectedInboxMarkdown = ""
                    loadedInboxBodyId = nil
                }
            } else if let currentId = selectedInboxId,
                      (selectedInboxDetail == nil || loadedInboxBodyId != currentId),
                      activeEditedInboxId != currentId {
                // Restore body if trimmed while window was closed
                await selectInboxItem(currentId)
            }
        } catch {
            if !silentError && context.isCurrentSession(sGen) && inboxListGeneration == lGen {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func selectInboxItem(_ id: String, notifyIfMissing: Bool = false) async {
        let previousId = selectedInboxId
        let previousDetail = selectedInboxDetail
        let previousMarkdown = selectedInboxMarkdown
        let previousLoadedId = loadedInboxBodyId
        selectedInboxId = id
        selectedInboxDetail = inboxItems.first(where: { $0.id == id })
        selectedInboxMarkdown = ""
        loadedInboxBodyId = nil
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
        inboxDetailGeneration += 1
        let dGen = inboxDetailGeneration
        loadingInboxBody = true
        defer {
            if inboxDetailGeneration == dGen { loadingInboxBody = false }
        }
        async let detailResult: Result<InboxItem, Error> = {
            do { return .success(try await api.getInbox(id: id)) }
            catch { return .failure(error) }
        }()
        async let mdFetch = try? api.getInboxMarkdown(id: id)
        let (res, md) = await (detailResult, mdFetch)
        guard context.isCurrentSession(sGen), inboxDetailGeneration == dGen, selectedInboxId == id else { return }
        switch res {
        case .success(let detail):
            if detail.deletedAt != nil {
                inboxItems.removeAll { $0.id == id }
                onRemoveResolvedEntityTitle?("inbox", id, true)
                if notifyIfMissing {
                    if let prev = previousId, prev != id, inboxItems.contains(where: { $0.id == prev }) {
                        selectedInboxId = prev
                        selectedInboxDetail = previousDetail
                        selectedInboxMarkdown = previousMarkdown
                        loadedInboxBodyId = previousLoadedId
                    } else {
                        selectedInboxId = inboxItems.first?.id
                        selectedInboxDetail = selectedInboxId.flatMap { sid in inboxItems.first(where: { $0.id == sid }) }
                        selectedInboxMarkdown = ""
                        loadedInboxBodyId = nil
                    }
                    context.showToast("收集条目不存在或已被删除", isError: true)
                }
                return
            }
            selectedInboxDetail = detail
            if let idx = inboxItems.firstIndex(where: { $0.id == id }) {
                inboxItems[idx] = detail.listSummary
            }
            if let md, !md.markdown.isEmpty {
                selectedInboxMarkdown = md.markdown
            } else {
                selectedInboxMarkdown = detail.extractedText ?? ""
            }
            // A plain-text preview after a failed Markdown fetch is read-only.
            // Both responses must succeed before exposing a writable document.
            if md != nil {
                loadedInboxBodyId = id
                if !inboxDraftIds.contains(id) && activeEditedInboxId != id {
                    inboxRemoteUpdatedIds.remove(id)
                }
            }
        case .failure(let error):
            if notifyIfMissing {
                if case let VitalError.server(status, _, _) = error, status == 404 || status == 410 {
                    inboxItems.removeAll { $0.id == id }
                    onRemoveResolvedEntityTitle?("inbox", id, true)
                    if let prev = previousId, prev != id, inboxItems.contains(where: { $0.id == prev }) {
                        selectedInboxId = prev
                        selectedInboxDetail = previousDetail
                        selectedInboxMarkdown = previousMarkdown
                        loadedInboxBodyId = previousLoadedId
                    } else {
                        selectedInboxId = inboxItems.first?.id
                        selectedInboxDetail = selectedInboxId.flatMap { sid in inboxItems.first(where: { $0.id == sid }) }
                        selectedInboxMarkdown = ""
                        loadedInboxBodyId = nil
                    }
                    context.showToast("收集条目不存在或已被删除", isError: true)
                    return
                }
            }
            if let md, !md.markdown.isEmpty {
                selectedInboxMarkdown = md.markdown
            } else {
                selectedInboxMarkdown = selectedInboxDetail?.extractedText ?? ""
            }
        }
    }

    func openInboxItemDeepLink(itemId: String) async {
        let gen = context.sessionGeneration
        deepLinkGeneration += 1
        let dGen = deepLinkGeneration
        onNavigateToInbox?()
        if !inboxItems.contains(where: { $0.id == itemId }) {
            inboxFilter = .all
            inboxTagFilter = nil
            await loadInbox(reset: true)
            guard context.isCurrentSession(gen), deepLinkGeneration == dGen else { return }
        }
        await selectInboxItem(itemId, notifyIfMissing: true)
        guard context.isCurrentSession(gen), deepLinkGeneration == dGen else { return }
        // If item lies beyond page 1 (50 items), prepend its fetched detail so sidebar selection stays visible.
        if let detail = selectedInboxDetail, detail.id == itemId, !inboxItems.contains(where: { $0.id == itemId }) {
            inboxItems.insert(detail.listSummary, at: 0)
        }
    }

    // MARK: - Uploads & Capture

    func resolveUploadURL(attachmentId: String) async -> URL? {
        guard let api = context.api else { return nil }
        if let resp = try? await api.getUploadUrl(id: attachmentId) {
            return VitalProtocol.externalSafeURL(resp.url)
        }
        return nil
    }

    /// Uploads a dropped or pasted image/file to Vital S3 and binds it to the owning entity.
    /// Returns the server-relative `/api/v1/uploads/<id>` path + filename + isImage flag, or nil on failure.
    func uploadEditorAttachment(
        data: Data,
        mime: String,
        filename: String,
        ownerType: String,
        ownerId: String
    ) async -> (url: String, name: String, isImage: Bool)? {
        guard let api = context.api else {
            context.showToast("请先登录后再上传附件", isError: true)
            return nil
        }
        let maxBytes = 25 * 1024 * 1024
        guard !data.isEmpty else {
            context.showToast("附件内容为空", isError: true)
            return nil
        }
        guard data.count <= maxBytes else {
            context.showToast("附件超过 25MB 大小限制", isError: true)
            return nil
        }
        let normalizedMime = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanName = filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "attachment" : filename
        guard InboxMedia.supportedEditorAttachmentMimes.contains(normalizedMime) else {
            context.showToast("不支持上传该文件类型（\(cleanName)）", isError: true)
            return nil
        }

        let gen = context.sessionGeneration
        var uploadedId: String? = nil
        do {
            let uploaded = try await api.uploadFile(data: data, mime: normalizedMime, filename: cleanName)
            uploadedId = uploaded.id
            guard !Task.isCancelled, context.isCurrentSession(gen) else {
                await discardOrphanUploads([uploaded.id], using: api)
                return nil
            }
            try await api.bindUpload(id: uploaded.id, ownerType: ownerType, ownerId: ownerId)
            uploadedId = nil
            guard !Task.isCancelled, context.isCurrentSession(gen) else { return nil }
            context.markLocalMutation()
            return (
                url: "/api/v1/uploads/\(uploaded.id)",
                name: cleanName,
                isImage: normalizedMime.hasPrefix("image/")
            )
        } catch {
            if let orphanId = uploadedId {
                await discardOrphanUploads([orphanId], using: api)
            }
            if context.isCurrentSession(gen), (error as? VitalError) != .cancelled, !(error is CancellationError) {
                context.showToast("附件上传失败：\(error.localizedDescription)", isError: true)
            }
            return nil
        }
    }

    private func discardOrphanUploads(_ ids: [String], using api: VitalAPI) async {
        guard !ids.isEmpty else { return }
        if Task.isCancelled {
            // Detached cleanup ensures DELETE requests still reach the server even when the parent Task is cancelled.
            Task.detached(priority: .utility) {
                for id in ids {
                    await api.discardUpload(id: id)
                }
            }
        } else {
            for id in ids {
                await api.discardUpload(id: id)
            }
        }
    }

    @discardableResult
    func captureInbox(
        title: String,
        url: String?,
        markdown: String?,
        attachments: [InboxMedia] = []
    ) async -> Bool {
        guard let api = context.api else { return false }
        let gen = context.sessionGeneration
        for att in attachments {
            if !InboxMedia.supportedInboxAssetMimes.contains(att.mime.lowercased()) {
                context.showToast("收集箱附件仅支持图片或视频（不支持 \(att.filename)）", isError: true)
                return false
            }
        }

        var body: [String: Any] = ["source": "manual"]
        let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedURL = VitalProtocol.normalizedWebURL(rawURL)
        if let rawURL, !rawURL.isEmpty, normalizedURL == nil {
            context.showToast("请输入有效的 http:// 或 https:// 网页链接", isError: true)
            return false
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMd = markdown?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasUserNote = (trimmedMd?.isEmpty == false)

        // Reserve the intent ID before the first POST. Losing its response
        // must not create a second manual capture when the queue replays it.
        let offlineTitle = String((trimmedTitle.isEmpty ? (normalizedURL ?? "未命名收集") : trimmedTitle).prefix(500))
        var captureFields = ["title": offlineTitle]
        captureFields["url"] = normalizedURL
        if let md = trimmedMd, !md.isEmpty { captureFields["markdown"] = md }
        let intent = OfflineOperation(kind: .createInbox, payload: captureFields, label: offlineTitle)

        var unboundUploadIds: [String] = []
        do {
            // Upload temporary media files FIRST so a transient upload error never leaves duplicate inbox records.
            var uploadedAssets: [(id: String, filename: String)] = []
            for att in attachments {
                if Task.isCancelled || !context.isCurrentSession(gen) {
                    await discardOrphanUploads(unboundUploadIds, using: api)
                    unboundUploadIds.removeAll()
                    return false
                }
                let data = try await att.loadData()
                guard !Task.isCancelled, context.isCurrentSession(gen) else { throw VitalError.cancelled }
                let uploaded = try await api.uploadFile(data: data, mime: att.mime, filename: att.filename)
                unboundUploadIds.append(uploaded.id)
                guard !Task.isCancelled, context.isCurrentSession(gen) else {
                    await discardOrphanUploads(unboundUploadIds, using: api)
                    unboundUploadIds.removeAll()
                    return false
                }
                uploadedAssets.append((id: uploaded.id, filename: att.filename))
            }

            if let u = normalizedURL {
                let fallbackURLTitle = String(u.prefix(500))
                let preview: [String: Any]?
                do {
                    preview = try await api.extractInboxPreviewRaw(url: u)
                } catch VitalError.cancelled {
                    await discardOrphanUploads(unboundUploadIds, using: api)
                    unboundUploadIds.removeAll()
                    return false
                } catch {
                    preview = nil
                }
                if Task.isCancelled || !context.isCurrentSession(gen) {
                    await discardOrphanUploads(unboundUploadIds, using: api)
                    unboundUploadIds.removeAll()
                    return false
                }
                if let preview {
                    let extractedTitle = (preview["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let rawFinal = !trimmedTitle.isEmpty ? trimmedTitle : (extractedTitle?.isEmpty == false ? extractedTitle! : fallbackURLTitle)
                    body["title"] = String(rawFinal.prefix(500))
                    body["originalUrl"] = (preview["originalUrl"] as? String) ?? u
                    if let canonical = preview["canonicalUrl"] as? String, !canonical.isEmpty { body["canonicalUrl"] = canonical }
                    // Server `docOnWrite` ignores `markdown` if `contentJson` is sent; preserve user note if typed!
                    if !hasUserNote, let contentJson = preview["contentJson"], !(contentJson is NSNull) {
                        body["contentJson"] = contentJson
                    }
                    if let text = preview["extractedText"] as? String, !text.isEmpty { body["extractedText"] = text }
                    if let excerpt = preview["excerpt"] as? String, !excerpt.isEmpty { body["excerpt"] = excerpt }
                    if let byline = preview["byline"] as? String, !byline.isEmpty { body["byline"] = byline }
                    if let site = preview["siteName"] as? String, !site.isEmpty { body["siteName"] = site }
                    if hasUserNote, let md = trimmedMd {
                        let extractedBody = (preview["extractedText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        body["markdown"] = extractedBody.isEmpty ? md : "\(md)\n\n---\n\n\(extractedBody)"
                    }
                } else {
                    body["title"] = String((trimmedTitle.isEmpty ? fallbackURLTitle : trimmedTitle).prefix(500))
                    body["originalUrl"] = u
                    if let md = trimmedMd, !md.isEmpty { body["markdown"] = md }
                }
            } else {
                body["title"] = String((trimmedTitle.isEmpty ? (attachments.first?.filename ?? "未命名收集") : trimmedTitle).prefix(500))
                if let md = trimmedMd, !md.isEmpty { body["markdown"] = md }
            }
            if Task.isCancelled || !context.isCurrentSession(gen) {
                await discardOrphanUploads(unboundUploadIds, using: api)
                unboundUploadIds.removeAll()
                return false
            }
            var created = try await api.createInbox(body: body, idempotencyKey: intent.inboxIdempotencyKey)
            guard !Task.isCancelled, context.isCurrentSession(gen) else {
                await discardOrphanUploads(unboundUploadIds, using: api)
                unboundUploadIds.removeAll()
                return false
            }
            context.markLocalMutation()
            if !uploadedAssets.isEmpty {
                var existingAssets: [InboxAsset] = []
                if normalizedURL != nil {
                    // Server may idempotently reuse an existing inbox item for the same URL;
                    // fetch its current assets first so newly uploaded files are appended instead of wiping old ones.
                    let existingDetail = try await api.getInbox(id: created.id)
                    existingAssets = existingDetail.assets ?? []
                    guard !Task.isCancelled, context.isCurrentSession(gen) else {
                        await discardOrphanUploads(unboundUploadIds, using: api)
                        unboundUploadIds.removeAll()
                        return false
                    }
                }
                let payload = InboxAssetPatch(existing: existingAssets, adding: uploadedAssets)
                created = try await api.patchInboxAssets(id: created.id, assets: payload)
                unboundUploadIds.removeAll()
                guard context.isCurrentSession(gen) else { return false }
                context.markLocalMutation()
            }
            let existingItem = inboxItems.first(where: { $0.id == created.id })
                ?? (selectedInboxDetail?.id == created.id ? selectedInboxDetail : nil)
            let alreadyUnread = (existingItem?.deletedAt == nil && existingItem?.status == "unread")
            if created.status == "unread" && !alreadyUnread {
                onAdjustInboxPending?(1)
            }
            let statusMatches = (inboxFilter == .all || inboxFilter.rawValue == created.status)
            let tagMatches = (inboxTagFilter == nil || created.tagIds.contains(inboxTagFilter!))
            inboxItems.removeAll { $0.id == created.id }
            if statusMatches && tagMatches {
                inboxItems.insert(created.listSummary, at: 0)
            }
            let canAutoSelect = (isInboxSectionActive?() == true)
                && statusMatches && tagMatches
                && (selectedInboxId.map { !inboxDraftIds.contains($0) } ?? true)
            if canAutoSelect {
                await selectInboxItem(created.id)
                guard context.isCurrentSession(gen) else { return false }
            }
            context.showToast("已保存到收集箱")
            return true
        } catch VitalError.cancelled {
            await discardOrphanUploads(unboundUploadIds, using: api)
            unboundUploadIds.removeAll()
            return false
        } catch VitalError.network {
            await discardOrphanUploads(unboundUploadIds, using: api)
            unboundUploadIds.removeAll()
            guard context.isCurrentSession(gen) else { return false }
            if attachments.isEmpty {
                guard context.offlineWrites.enqueue(intent) else { return false }
                context.showToast("网络离线，收集已暂存，联网后自动同步")
                return true
            } else {
                context.showToast("离线状态下无法上传附件，请联网后重试", isError: true)
                return false
            }
        } catch {
            await discardOrphanUploads(unboundUploadIds, using: api)
            unboundUploadIds.removeAll()
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    /// The drop handler captures both values synchronously. Never resolve the
    /// destination from the selection after the provider returns its data.
    func receiveInboxMedia(_ media: [InboxMedia], itemId: String?, generation: Int) async {
        guard context.isCurrentSession(generation), context.isAuthenticated else { return }
        var accepted = itemId == nil ? (readQuickCreatePendingMedia?() ?? []) : pendingInboxUploads.map(\.media)
        var rejected = 0
        for entry in media {
            guard InboxMedia.supportedInboxAssetMimes.contains(entry.mime.lowercased()),
                  InboxMedia.canAppend(entry, to: accepted) else {
                rejected += 1
                continue
            }
            accepted.append(entry)
            if let itemId {
                pendingInboxUploads.append(PendingInboxUpload(itemId: itemId, media: entry))
            }
        }
        if rejected > 0 {
            context.showToast("已跳过 \(rejected) 个超限或不支持的附件", isError: true)
        }
        if itemId != nil {
            await drainPendingInboxUploads()
        } else if !accepted.isEmpty {
            onSetQuickCreateInput?(nil, accepted)
            onPresentQuickCreateInbox?()
        }
    }

    private func drainPendingInboxUploads() async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        guard !(uploadingInboxAsset && uploadingInboxAssetGen == gen) else { return }
        uploadingInboxAsset = true
        uploadingInboxAssetGen = gen
        defer {
            if uploadingInboxAssetGen == gen {
                uploadingInboxAsset = false
                uploadingInboxAssetGen = nil
            }
        }

        while !pendingInboxUploads.isEmpty {
            guard context.isCurrentSession(gen) else { return }
            let job = pendingInboxUploads.removeFirst()
            do {
                let data = try await job.media.loadData()
                guard context.isCurrentSession(gen) else { return }
                // Always read fresh server detail if local item hasn't loaded its `assets` yet so existing attachments are never overwritten.
                let latestItem: InboxItem
                if selectedInboxDetail?.id == job.itemId, let det = selectedInboxDetail, det.assets != nil, !loadingInboxBody {
                    latestItem = det
                } else {
                    latestItem = try await api.getInbox(id: job.itemId)
                    guard context.isCurrentSession(gen) else { return }
                }
                let updated = try await uploadAndAttach(data: data, mime: job.media.mime, filename: job.media.filename, to: latestItem)
                guard context.isCurrentSession(gen) else { return }
                context.markLocalMutation()
                if selectedInboxId == updated.id {
                    selectedInboxDetail = updated
                }
                if let idx = inboxItems.firstIndex(where: { $0.id == updated.id }) {
                    inboxItems[idx] = updated.listSummary
                }
                context.showToast("已附加「\(job.media.filename)」")
            } catch VitalError.cancelled {
                continue
            } catch {
                if context.isCurrentSession(gen) {
                    context.showToast("上传「\(job.media.filename)」失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    func deleteInboxAsset(item: InboxItem, attachmentId: String) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        let remaining = (item.assets ?? []).filter { $0.attachmentId != attachmentId }
        let payload = InboxAssetPatch(existing: remaining)
        do {
            let updated = try await api.patchInboxAssets(id: item.id, assets: payload)
            guard context.isCurrentSession(gen) else { return }
            context.markLocalMutation()
            if selectedInboxId == updated.id {
                selectedInboxDetail = updated
            }
            if let idx = inboxItems.firstIndex(where: { $0.id == updated.id }) {
                inboxItems[idx] = updated.listSummary
            }
            context.showToast("已移除附件")
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func uploadAndAttach(data: Data, mime: String, filename: String, to item: InboxItem) async throws -> InboxItem {
        guard let api = context.api else { throw VitalError.unauthorized }
        let gen = context.sessionGeneration
        // Server `PATCH /api/v1/inbox/:id/assets` validates `INBOX_ASSET_MIME_TYPES` and auto-binds `tmp` attachments;
        // if anything fails or is cancelled before binding completes, discard the temporary upload to avoid orphan objects.
        var unboundUploadIds: [String] = []
        do {
            let uploaded = try await api.uploadFile(data: data, mime: mime, filename: filename)
            unboundUploadIds.append(uploaded.id)
            guard !Task.isCancelled, context.isCurrentSession(gen) else {
                await discardOrphanUploads(unboundUploadIds, using: api)
                unboundUploadIds.removeAll()
                throw VitalError.cancelled
            }
            let assetsPayload = InboxAssetPatch(existing: item.assets ?? [], adding: [(uploaded.id, filename)])
            let updated = try await api.patchInboxAssets(id: item.id, assets: assetsPayload)
            unboundUploadIds.removeAll()
            return updated
        } catch {
            await discardOrphanUploads(unboundUploadIds, using: api)
            unboundUploadIds.removeAll()
            throw error
        }
    }

    // MARK: - Drafts

    func loadInboxDraft(itemId: String) -> InboxDraft? {
        guard let session = context.session else { return nil }
        return context.accountStore.loadInboxDrafts(origin: session.origin, userId: session.user.id)[itemId]
    }

    func latestInboxDraft(itemId: String) -> InboxDraft? {
        loadInboxDraft(itemId: itemId)
    }

    func saveLocalInboxDraft(_ draft: InboxDraft) {
        guard let session = context.session else { return }
        context.accountStore.saveInboxDraft(draft, origin: session.origin, userId: session.user.id)
        // Only publish changes to the sidebar indicator. Keep the body in a single cache.
        if !inboxDraftIds.contains(draft.itemId) {
            inboxDraftIds.insert(draft.itemId)
        }
    }

    func saveInboxDraft(_ draft: InboxDraft) {
        saveLocalInboxDraft(draft)
    }

    func clearLocalInboxDraft(itemId: String) {
        if inboxDraftIds.contains(itemId) {
            inboxDraftIds.remove(itemId)
        }
        if let session = context.session {
            context.accountStore.removeInboxDraft(itemId: itemId, origin: session.origin, userId: session.user.id)
        }
    }

    func clearInboxDraft(itemId: String) {
        clearLocalInboxDraft(itemId: itemId)
    }

    // MARK: - Mutations (Update, Archive, Convert, Delete)

    @discardableResult
    func updateInboxItem(
        _ item: InboxItem,
        patch: InboxPatch,
        submittedDraft: InboxDraft? = nil
    ) async -> Bool {
        guard let api = context.api else { return false }
        let gen = context.sessionGeneration
        // A deep link can recreate the editor while the original view's
        // request is in flight. Serialize content edits across view lifetimes.
        let editsContent = patch.title.isChanged || patch.markdown.isChanged
        if editsContent && !savingInboxEdits.insert(item.id).inserted {
            context.showToast("上一版仍在保存，请稍后再保存当前草稿", isError: true)
            return false
        }
        defer {
            if editsContent && context.isCurrentSession(gen) { savingInboxEdits.remove(item.id) }
        }
        let snapshot = editsContent ? (submittedDraft ?? loadInboxDraft(itemId: item.id)) : nil
        var normalizedPatch = patch
        // When clearing markdown body explicitly, also clear extractedText/contentJson so server `docOnWrite` doesn't resurrect old text.
        if case .value(let md) = normalizedPatch.markdown,
           md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            normalizedPatch.markdown = .value("")
            normalizedPatch.extractedText = .null
            normalizedPatch.clearContentJson = true
        }
        let submittedMarkdown: String?
        if case .value(let md) = normalizedPatch.markdown {
            submittedMarkdown = md
        } else {
            submittedMarkdown = nil
        }

        do {
            let wasUnread = (item.status == "unread")
            let updated = try await api.updateInboxItem(id: item.id, patch: normalizedPatch)
            guard context.isCurrentSession(gen) else { return false }
            context.markLocalMutation()
            if editsContent, let latest = loadInboxDraft(itemId: item.id) {
                if latest == snapshot {
                    clearLocalInboxDraft(itemId: item.id)
                } else {
                    // Preserve edits made while the PATCH was in flight, even
                    // if the user has already navigated to another item.
                    saveLocalInboxDraft(InboxDraft(
                        itemId: item.id,
                        title: latest.title,
                        body: latest.body,
                        baseTitle: updated.title,
                        baseBody: submittedMarkdown ?? latest.baseBody,
                        updatedAt: latest.updatedAt
                    ))
                }
            }
            onSyncResolvedEntityTitle?(
                "inbox",
                updated.id,
                updated.title,
                ReportInboxEmbed(id: updated.id, title: updated.title, status: updated.status, deletedAt: updated.deletedAt)
            )
            let nowUnread = (updated.status == "unread")
            if wasUnread && !nowUnread {
                onAdjustInboxPending?(-1)
            } else if !wasUnread && nowUnread {
                onAdjustInboxPending?(1)
            }
            let statusMatches = (inboxFilter == .all || inboxFilter.rawValue == updated.status)
            let tagMatches = (inboxTagFilter == nil || updated.tagIds.contains(inboxTagFilter!))
            if statusMatches && tagMatches {
                if let idx = inboxItems.firstIndex(where: { $0.id == item.id }) {
                    inboxItems[idx] = updated.listSummary
                }
                if selectedInboxId == item.id {
                    selectedInboxDetail = updated
                    if let submittedMarkdown {
                        // Update UI immediately so saving completes cleanly without blocking on a secondary GET
                        // (and stays resilient if network drops right after PATCH), then refresh canonical server
                        // markdown asynchronously in the background.
                        selectedInboxMarkdown = submittedMarkdown
                        loadedInboxBodyId = item.id
                        inboxRemoteUpdatedIds.remove(item.id)
                        inboxDetailGeneration += 1
                        loadingInboxBody = false
                        let dGen = inboxDetailGeneration
                        let itemId = item.id
                        let fallbackExtracted = updated.extractedText ?? ""
                        Task { [weak self] in
                            guard let self else { return }
                            guard let serverMd = try? await api.getInboxMarkdown(id: itemId) else { return }
                            guard self.context.isCurrentSession(gen),
                                  self.inboxDetailGeneration == dGen,
                                  self.selectedInboxId == itemId,
                                  !self.inboxDraftIds.contains(itemId),
                                  self.activeEditedInboxId != itemId else { return }
                            self.selectedInboxMarkdown = !serverMd.markdown.isEmpty
                                ? serverMd.markdown
                                : fallbackExtracted
                            self.loadedInboxBodyId = itemId
                        }
                    }
                }
            } else {
                // Item moved out of current status or tag filter (e.g., archived from "unread" or active tag removed)
                inboxItems.removeAll { $0.id == item.id }
                if selectedInboxId == item.id {
                    selectedInboxId = inboxItems.first?.id
                    if let next = selectedInboxId {
                        await selectInboxItem(next)
                    } else {
                        inboxDetailGeneration += 1
                        selectedInboxDetail = nil
                        selectedInboxMarkdown = ""
                        loadedInboxBodyId = nil
                    }
                }
            }
            if context.isCurrentSession(gen) {
                context.showToast("已更新收集条目")
            }
            return true
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    @discardableResult
    func updateInboxItem(
        _ item: InboxItem,
        fields: [String: Any],
        submittedDraft: InboxDraft? = nil
    ) async -> Bool {
        await updateInboxItem(item, patch: InboxPatch(from: fields), submittedDraft: submittedDraft)
    }

    func updateInboxStatus(_ item: InboxItem, status: String) async {
        await updateInboxItem(item, patch: InboxPatch(status: .value(status)))
    }

    func archiveInboxItem(_ item: InboxItem) async {
        await updateInboxStatus(item, status: "archived")
    }

    @discardableResult
    func convertInboxToTask(_ item: InboxItem, listId: String? = nil, title: String? = nil) async -> Bool {
        guard let api = context.api else { return false }
        let gen = context.sessionGeneration
        let wasUnread = (item.status == "unread")
        let targetListId = (listId?.hasPrefix("smart:") == false ? listId : nil) ?? defaultInboxListUUID?()
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let res = try await api.convertInbox(
                id: item.id,
                listId: targetListId,
                title: (cleanTitle?.isEmpty == false) ? cleanTitle : nil
            )
            guard context.isCurrentSession(gen) else { return false }
            context.markLocalMutation()
            clearLocalInboxDraft(itemId: item.id)
            inboxRemoteUpdatedIds.remove(item.id)
            if inboxFilter == .all || inboxFilter == .converted {
                if let idx = inboxItems.firstIndex(where: { $0.id == item.id }) {
                    inboxItems[idx] = res.inbox.listSummary
                }
                if selectedInboxId == item.id {
                    selectedInboxDetail = res.inbox
                }
            } else {
                inboxItems.removeAll { $0.id == item.id }
                if selectedInboxId == item.id {
                    selectedInboxId = inboxItems.first?.id
                    if let next = selectedInboxId {
                        await selectInboxItem(next)
                    } else {
                        selectedInboxDetail = nil
                        selectedInboxMarkdown = ""
                        loadedInboxBodyId = nil
                    }
                }
            }
            if wasUnread {
                onAdjustInboxPending?(-1)
            }
            onTaskCreated?(res.task)
            await onRefreshTaskCounts?()
            context.showToast("已转为待办「\(res.task.title)」")
            return true
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    @discardableResult
    func convertInboxItem(_ item: InboxItem, listId: String? = nil, title: String? = nil) async -> Bool {
        await convertInboxToTask(item, listId: listId, title: title)
    }

    func deleteInboxItem(_ item: InboxItem) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        let wasUnread = (item.status == "unread")
        do {
            try await api.deleteInbox(id: item.id)
            guard context.isCurrentSession(gen) else { return }
            context.markLocalMutation()
            clearLocalInboxDraft(itemId: item.id)
            inboxRemoteUpdatedIds.remove(item.id)
            onRemoveResolvedEntityTitle?("inbox", item.id, true)
            if wasUnread { onAdjustInboxPending?(-1) }
            inboxItems.removeAll { $0.id == item.id }
            if selectedInboxId == item.id {
                selectedInboxId = inboxItems.first?.id
                if let next = selectedInboxId {
                    await selectInboxItem(next)
                } else {
                    selectedInboxDetail = nil
                    selectedInboxMarkdown = ""
                    loadedInboxBodyId = nil
                }
            }
            context.showToast("已删除收集条目")
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: - System Service Capture

    func handleSystemServiceCapture(text: String?, fileURLs: [URL], imageData: (Data, String, String)? = nil) {
        let gen = context.sessionGeneration
        if let imageData {
            onSetQuickCreateInput?(text ?? "", [InboxMedia(data: imageData.0, mime: imageData.1, filename: imageData.2)])
            onPresentQuickCreateInbox?()
            return
        }
        if !fileURLs.isEmpty {
            onSetQuickCreateInput?(nil, [])
            Task {
                var mediaList: [InboxMedia] = []
                var textSnippets: [String] = []
                var rejectedCount = 0

                for rawURL in fileURLs {
                    guard mediaList.count + textSnippets.count < InboxMedia.maxItems,
                          let valid = InboxMedia.validatedLocalFile(rawURL, allowedMimes: InboxMedia.supportedInboxFileMimes) else {
                        rejectedCount += 1
                        continue
                    }
                    if valid.mime.hasPrefix("text/") {
                        let data = try? await valid.loadData()
                        guard self.context.isCurrentSession(gen) else { return }
                        guard let data else {
                            rejectedCount += 1
                            continue
                        }
                        let content = String(data: data, encoding: .utf8) ?? ""
                        textSnippets.append(content.isEmpty ? valid.filename : "\(valid.filename)\n\n\(content.prefix(8000))")
                    } else if InboxMedia.supportedInboxAssetMimes.contains(valid.mime.lowercased()) {
                        mediaList.append(valid)
                    } else {
                        rejectedCount += 1
                    }
                }
                guard self.context.isCurrentSession(gen) else { return }
                if mediaList.isEmpty && textSnippets.isEmpty {
                    if rejectedCount > 0 {
                        self.context.showToast("已跳过 \(rejectedCount) 个超限或不支持的文件", isError: true)
                    } else {
                        self.context.showToast("所选文件不支持收集或为空", isError: true)
                    }
                    return
                }
                let initialText = textSnippets.isEmpty ? "" : textSnippets.joined(separator: "\n\n---\n\n")
                self.onSetQuickCreateInput?(initialText, mediaList)
                if rejectedCount > 0 {
                    self.context.showToast("已跳过 \(rejectedCount) 个超限或不支持的文件", isError: true)
                }
                self.onPresentQuickCreateInbox?()
            }
            return
        }
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            onSetQuickCreateInput?(trimmed, [])
            onPresentQuickCreateInbox?()
        } else {
            onSetQuickCreateInput?(nil, [])
        }
    }

    // MARK: - Incremental Sync Merge

    func mergeInbox(_ incoming: [InboxItem]) {
        var map = Dictionary(inboxItems.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        for item in incoming {
            let statusMatches = (inboxFilter == .all || inboxFilter.rawValue == item.status)
            let tagMatches = (inboxTagFilter == nil || item.tagIds.contains(inboxTagFilter!))
            if item.deletedAt != nil {
                map.removeValue(forKey: item.id)
                clearLocalInboxDraft(itemId: item.id)
                inboxRemoteUpdatedIds.remove(item.id)
                onRemoveResolvedEntityTitle?("inbox", item.id, true)
            } else if statusMatches && tagMatches {
                map[item.id] = item.listSummary
                onSyncResolvedEntityTitle?(
                    "inbox",
                    item.id,
                    item.title,
                    ReportInboxEmbed(id: item.id, title: item.title, status: item.status, deletedAt: nil)
                )
            } else {
                map.removeValue(forKey: item.id)
            }
        }
        inboxItems = map.values.sorted { $0.capturedAt > $1.capturedAt }
    }

    /// Merges incremental inbox changes, updates unread badge locally when exact, and reports
    /// whether the selected detail needs reloading or Today needs refreshing for accurate pulse count.
    func applyInboxChanges(_ changes: [InboxItem], isSelfEcho: Bool) -> (reloadInboxId: String?, needsTodayRefreshForInbox: Bool) {
        guard !changes.isEmpty else { return (nil, false) }
        let inboxActive = (isInboxSectionActive?() == true)
        var preMergeInboxUnread: [String: Bool] = [:]
        let preMergeInboxWasEmpty = inboxItems.isEmpty
        if !isSelfEcho {
            let existingById = Dictionary(inboxItems.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            for item in changes where preMergeInboxUnread[item.id] == nil {
                if let existing = existingById[item.id] {
                    preMergeInboxUnread[item.id] = (existing.deletedAt == nil && existing.status == "unread")
                } else if let det = selectedInboxDetail, det.id == item.id {
                    preMergeInboxUnread[item.id] = (det.deletedAt == nil && det.status == "unread")
                }
            }
        }

        var reloadInboxId: String? = nil
        if inboxActive || !inboxItems.isEmpty {
            mergeInbox(changes)
            if let openId = selectedInboxId, let match = changes.last(where: { $0.id == openId }) {
                if match.deletedAt != nil {
                    inboxRemoteUpdatedIds.remove(openId)
                    selectedInboxId = inboxItems.first?.id
                    selectedInboxDetail = nil
                    selectedInboxMarkdown = ""
                    loadedInboxBodyId = nil
                    reloadInboxId = selectedInboxId
                } else if !isSelfEcho || match.updatedAt != selectedInboxDetail?.updatedAt {
                    if inboxDraftIds.contains(openId) || activeEditedInboxId == openId {
                        inboxRemoteUpdatedIds.insert(openId)
                    } else {
                        reloadInboxId = openId
                    }
                }
            }
        }

        var needsTodayRefreshForInbox = false
        if !isSelfEcho {
            var latestInboxById: [String: InboxItem] = [:]
            for item in changes {
                latestInboxById[item.id] = item
            }
            let canAdjustLocally = (inboxFilter == .all && inboxTagFilter == nil && inboxNextCursor == nil && !inboxTrimmedOnClose)
            var unreadDelta = 0
            var allAccountedFor = canAdjustLocally
            if allAccountedFor {
                for (id, item) in latestInboxById {
                    let isNowUnread = (item.deletedAt == nil && item.status == "unread")
                    if let wasUnread = preMergeInboxUnread[id] {
                        if !wasUnread && isNowUnread { unreadDelta += 1 }
                        else if wasUnread && !isNowUnread { unreadDelta -= 1 }
                    } else if isNowUnread && (item.createdAt == item.updatedAt || !preMergeInboxWasEmpty || inboxActive) {
                        unreadDelta += 1
                    } else {
                        allAccountedFor = false
                        break
                    }
                }
            }
            if allAccountedFor {
                onAdjustInboxPending?(unreadDelta)
            } else {
                needsTodayRefreshForInbox = true
            }
        }

        return (reloadInboxId, needsTodayRefreshForInbox)
    }

    // MARK: - Lifecycle Cleanup

    func trimMemory() {
        inboxDetailGeneration += 1
        loadingInboxBody = false
        selectedInboxMarkdown = ""
        selectedInboxDetail = nil
        loadedInboxBodyId = nil
        if inboxItems.count > 20 {
            inboxItems = Array(inboxItems.prefix(20))
            inboxNextCursor = nil
            inboxTrimmedOnClose = true
        }
    }

    func clearForSignOut() {
        inboxListGeneration += 1
        inboxDetailGeneration += 1
        deepLinkGeneration += 1
        uploadingInboxAssetGen = nil
        if uploadingInboxAsset { uploadingInboxAsset = false }
        inboxTrimmedOnClose = false
        pendingInboxUploads.removeAll()
        savingInboxEdits.removeAll()
        inboxTagFilter = nil
        inboxFilter = .unread
        loadingInbox = false
        loadingMoreInbox = false
        loadingInboxBody = false
        inboxItems = []
        inboxNextCursor = nil
        selectedInboxId = nil
        selectedInboxDetail = nil
        selectedInboxMarkdown = ""
        loadedInboxBodyId = nil
        activeEditedInboxId = nil
        if !inboxRemoteUpdatedIds.isEmpty { inboxRemoteUpdatedIds = [] }
        inboxDraftIds = []
    }
}
