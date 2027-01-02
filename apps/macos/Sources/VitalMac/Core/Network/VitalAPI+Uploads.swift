import Foundation

// MARK: - Uploads (Multipart Presign)

extension VitalAPI {
    func abortUpload(id: String) async {
        guard let safeId = try? Self.pathSegment(id) else { return }
        if Task.isCancelled {
            Task.detached(priority: .utility) { [self] in
                try? await self.requestVoid(method: "POST", path: "/api/v1/uploads/\(safeId)/abort", bodyDict: [:], allowRefresh: false)
            }
            return
        }
        do {
            try await requestVoid(method: "POST", path: "/api/v1/uploads/\(safeId)/abort", bodyDict: [:], allowRefresh: false)
        } catch VitalError.cancelled {
            Task.detached(priority: .utility) { [self] in
                try? await self.requestVoid(method: "POST", path: "/api/v1/uploads/\(safeId)/abort", bodyDict: [:], allowRefresh: false)
            }
        } catch {
            // Best-effort multipart abort cleanup
        }
    }

    func discardUpload(id: String) async {
        guard let safeId = try? Self.pathSegment(id) else { return }
        if Task.isCancelled {
            Task.detached(priority: .utility) { [self] in
                try? await self.requestVoid(method: "DELETE", path: "/api/v1/uploads/\(safeId)", allowRefresh: false)
            }
            return
        }
        do {
            try await requestVoid(method: "DELETE", path: "/api/v1/uploads/\(safeId)", allowRefresh: false)
        } catch VitalError.cancelled {
            Task.detached(priority: .utility) { [self] in
                try? await self.requestVoid(method: "DELETE", path: "/api/v1/uploads/\(safeId)", allowRefresh: false)
            }
        } catch {
            // Best-effort orphan upload cleanup
        }
    }

    func uploadFile(data: Data, mime: String, filename: String) async throws -> UploadCompleteResponse {
        guard !data.isEmpty else {
            throw VitalError.server(status: 400, code: nil, message: "附件内容为空")
        }
        let initResp: UploadInitResponse = try await request(
            method: "POST",
            path: "/api/v1/uploads",
            bodyDict: ["mime": mime, "size": data.count, "filename": filename]
        )
        let safeUploadId = try Self.pathSegment(initResp.id)
        guard initResp.partSize > 0, initResp.totalParts > 0 else {
            await abortUpload(id: initResp.id)
            throw VitalError.network("服务端返回的分片参数无效")
        }
        do {
            var completedParts: [[String: Any]] = []
            for partNumber in 1...initResp.totalParts {
                let start = (partNumber - 1) * initResp.partSize
                let end = min(partNumber * initResp.partSize, data.count)
                guard start < end else { break }
                let chunk = data.subdata(in: start..<end)
                let presigned: PartPresignResponse = try await request(
                    method: "POST",
                    path: "/api/v1/uploads/\(safeUploadId)/parts/\(partNumber)",
                    bodyDict: [:]
                )
                guard let putURL = URL(string: presigned.url),
                      let putScheme = putURL.scheme?.lowercased(),
                      let putHost = putURL.host, !putHost.isEmpty,
                      putScheme == "https" || (putScheme == "http" && VitalProtocol.isLoopbackHost(putHost)) else {
                    throw VitalError.invalidURL
                }
                var putReq = URLRequest(url: putURL)
                putReq.httpMethod = "PUT"
                putReq.setValue(mime, forHTTPHeaderField: "Content-Type")
                putReq.httpBody = chunk
                let resp: URLResponse
                do {
                    (_, resp) = try await transport.data(for: putReq)
                } catch is CancellationError {
                    throw VitalError.cancelled
                } catch let urlErr as URLError where urlErr.code == .cancelled {
                    throw VitalError.cancelled
                } catch {
                    throw VitalError.network(error.localizedDescription)
                }
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw VitalError.network("附件上传失败")
                }
                let etag = http.value(forHTTPHeaderField: "ETag") ?? http.value(forHTTPHeaderField: "Etag") ?? ""
                guard !etag.isEmpty else {
                    throw VitalError.network("对象存储未返回 ETag")
                }
                completedParts.append(["partNumber": partNumber, "etag": etag])
            }
            guard !completedParts.isEmpty else {
                throw VitalError.network("附件分片为空")
            }
            return try await request(
                method: "POST",
                path: "/api/v1/uploads/\(safeUploadId)/complete",
                bodyDict: ["parts": completedParts]
            )
        } catch {
            await abortUpload(id: initResp.id)
            throw error
        }
    }

    func bindUpload(id: String, ownerType: String, ownerId: String) async throws {
        try await requestVoid(
            method: "POST",
            path: "/api/v1/uploads/\(try Self.pathSegment(id))/bind",
            bodyDict: ["ownerType": ownerType, "ownerId": ownerId]
        )
    }

    func getUploadUrl(id: String) async throws -> UploadUrlResponse {
        try await request(path: "/api/v1/uploads/\(try Self.pathSegment(id))/url")
    }
}
