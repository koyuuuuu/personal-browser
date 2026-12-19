import SwiftUI

@MainActor
struct HomeSearchSuggestions: View {
    let query: String
    let engine: SearchEngine
    let select: (String) -> Void
    @State private var recent: [ResultSet] = []
    @State private var nextRequest: ContinuousClock.Instant?
    @State private var completedURL: URL?

    private struct ResultSet {
        let url: URL
        let input: String
        let values: [String]
        let received: ContinuousClock.Instant
        var fresh: Bool { received.duration(to: .now) < .seconds(60) }
    }

    // Reuse the connection across keystrokes. Results live only in this view.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 5
        return URLSession(configuration: configuration)
    }()

    private func matchingResults(for url: URL) -> [String] {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = recent.first(where: { $0.url == url && ($0.fresh || completedURL == url) }) {
            return exact.values
        }
        for result in recent where result.url.host == url.host && result.fresh {
            if input.hasPrefix(result.input) {
                let matches = result.values.filter { $0.lowercased().hasPrefix(input.lowercased()) }
                if !matches.isEmpty { return matches }
            }
        }
        return []
    }

    var body: some View {
        let endpoint = SearchSuggestions.endpoint(query, engine: engine)
        let choices = endpoint.map { matchingResults(for: $0) } ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(engine.label + "の検索候補").font(.headline).padding()
                ForEach(choices, id: \.self) { value in
                    Button { select(value) } label: {
                        HStack { Image(systemName: "magnifyingglass"); Text(value).multilineTextAlignment(.leading); Spacer() }
                            .padding().frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("searchCandidate-" + value)
                    Divider()
                }
                if choices.isEmpty {
                    if let endpoint, completedURL != endpoint {
                        ProgressView().padding()
                    } else {
                        Text("検索語を入力してください。候補がなくてもそのまま検索できます。")
                            .font(.footnote).foregroundStyle(.secondary).padding()
                    }
                }
            }.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).padding()
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("homeSearchSuggestions")
        .task(id: endpoint) {
            guard !Task.isCancelled else { return }
            completedURL = nil
            guard let endpoint else {
                nextRequest = nil
                recent.removeAll()
                return
            }
            if recent.contains(where: { $0.url == endpoint && $0.fresh }) {
                completedURL = endpoint
                return
            }
            do {
                // Leading request starts immediately. Rapid edits share a deadline
                // so typing cannot postpone the next request indefinitely.
                if let nextRequest, nextRequest > .now {
                    try await Task.sleep(until: nextRequest, clock: .continuous)
                }
                try Task.checkCancellation()
                nextRequest = .now.advanced(by: .milliseconds(80))
                let values = try await fetch(endpoint)
                try Task.checkCancellation()
                completedURL = endpoint
                let result = ResultSet(url: endpoint, input: query.trimmingCharacters(in: .whitespacesAndNewlines),
                                       values: values, received: .now)
                recent = [result] + Array(recent.filter { $0.url != endpoint && $0.fresh }.prefix(11))
            } catch {
                if !Task.isCancelled { completedURL = endpoint }
            }
        }
    }

    private func fetch(_ url: URL) async throws -> [String] {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-suggestion-fixture") {
            return [query + " one", query + " two"]
        }
        #endif
        let (data, response) = try await Self.session.data(from: url)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try SearchSuggestions.parse(data, engine: engine)
    }
}
