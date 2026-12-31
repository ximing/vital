import Foundation

enum UpdateChecker {
    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        let tag_name: String
        let html_url: String
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]
    }

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.34.1"
    }

    static func checkForUpdates(transport: URLSession = VitalAPI.defaultSession) async throws -> ReleaseUpdateInfo? {
        guard let url = URL(string: "https://api.github.com/repos/\(VitalProtocol.githubRepo)/releases/latest") else {
            throw VitalError.invalidURL
        }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("VitalMac/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await transport.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw VitalError.network("检查更新失败")
        }
        let rel = try JSONDecoder().decode(GitHubRelease.self, from: data)
        if rel.draft == true || rel.prerelease == true { return nil }
        guard VitalProtocol.isVersionNewer(latest: rel.tag_name, current: currentVersion) else {
            return nil
        }

        #if arch(arm64)
        let archHints = ["aarch64", "arm64"]
        #else
        let archHints = ["x86_64", "x64"]
        #endif

        let preferredAsset = rel.assets.first { asset in
            let n = asset.name.lowercased()
            return n.hasSuffix(".dmg") && n.contains("native") && archHints.contains { n.contains($0) }
        } ?? rel.assets.first { asset in
            let n = asset.name.lowercased()
            return n.hasSuffix(".dmg") && n.contains("native")
        }

        let htmlURL = URL(string: rel.html_url) ?? URL(string: "https://github.com/\(VitalProtocol.githubRepo)/releases")!
        let dlURL = preferredAsset.flatMap { URL(string: $0.browser_download_url) }
        return ReleaseUpdateInfo(
            version: rel.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV")),
            tagName: rel.tag_name,
            htmlURL: htmlURL,
            downloadURL: dlURL,
            notes: (rel.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}
