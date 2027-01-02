import Foundation
import Observation

/// Independently-observable quick search and full-text search store.
@MainActor
@Observable
final class SearchStore {
    @ObservationIgnored private let context: SessionContext

    var quickSearchResults: SearchResults = SearchResults(tasks: [], outcomes: [], inbox: [])
    var fullSearchHits: [SearchHit] = []
    var searching: Bool = false

    @ObservationIgnored private var searchGeneration: Int = 0

    init(context: SessionContext) {
        self.context = context
    }

    func performSearch(query: String) async {
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
        searchGeneration += 1
        let qGen = searchGeneration
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, context.online else {
            clearResults()
            if searching { searching = false }
            return
        }
        searching = true
        defer {
            if searchGeneration == qGen && searching { searching = false }
        }
        async let fast = try? api.searchAll(query: trimmed, limit: 8)
        async let deep = try? api.search(query: trimmed, limit: 25)
        let (fastRes, deepRes) = await (fast, deep)
        guard context.isCurrentSession(sGen), searchGeneration == qGen else { return }
        if let fastRes, quickSearchResults != fastRes { quickSearchResults = fastRes }
        if let deepRes, fullSearchHits != deepRes.items { fullSearchHits = deepRes.items }
    }

    func runQuickSearch(query: String, limit: Int = 8) async {
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
        searchGeneration += 1
        let qGen = searchGeneration
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, context.online else {
            let emptyQuick = SearchResults(tasks: [], outcomes: [], inbox: [])
            if quickSearchResults != emptyQuick { quickSearchResults = emptyQuick }
            if searching { searching = false }
            return
        }
        searching = true
        defer {
            if searchGeneration == qGen && searching { searching = false }
        }
        if let fastRes = try? await api.searchAll(query: trimmed, limit: limit),
           context.isCurrentSession(sGen), searchGeneration == qGen {
            if quickSearchResults != fastRes { quickSearchResults = fastRes }
        }
    }

    func runFullSearch(query: String, limit: Int = 25) async {
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
        searchGeneration += 1
        let qGen = searchGeneration
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, context.online else {
            if !fullSearchHits.isEmpty { fullSearchHits = [] }
            if searching { searching = false }
            return
        }
        searching = true
        defer {
            if searchGeneration == qGen && searching { searching = false }
        }
        if let deepRes = try? await api.search(query: trimmed, limit: limit),
           context.isCurrentSession(sGen), searchGeneration == qGen {
            if fullSearchHits != deepRes.items { fullSearchHits = deepRes.items }
        }
    }

    func clearResults() {
        let emptyQuick = SearchResults(tasks: [], outcomes: [], inbox: [])
        if quickSearchResults != emptyQuick { quickSearchResults = emptyQuick }
        if !fullSearchHits.isEmpty { fullSearchHits = [] }
    }

    func trimMemory() {
        clearResults()
    }

    func clearForSignOut() {
        searchGeneration += 1
        if searching { searching = false }
        clearResults()
    }
}
