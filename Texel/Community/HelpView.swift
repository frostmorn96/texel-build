import SwiftUI

// MARK: - Content

/// The help articles: `https://intrapixel.com/texel/help.json`, the last good copy of it on the device, or the copy
/// bundled with the app. Written by the website's tools; titles and bodies come in each language the site has.
struct HelpLibrary: Decodable, Equatable {
    var version: Int
    var updated: String?
    var articles: [HelpArticle]

    init(version: Int = 1, updated: String? = nil, articles: [HelpArticle]) {
        (self.version, self.updated, self.articles) = (version, updated, articles)
    }

    private enum CodingKeys: String, CodingKey { case version, updated, articles }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        updated = try? c.decodeIfPresent(String.self, forKey: .updated)
        // One broken article doesn't hide the others.
        articles = ((try? c.decode([Lenient<HelpArticle>].self, forKey: .articles)) ?? []).compactMap(\.value)
    }

    func article(_ id: String) -> HelpArticle? { articles.first { $0.id == id } }

    static func decode(_ data: Data) -> HelpLibrary? {
        guard let library = try? JSONDecoder().decode(HelpLibrary.self, from: data), !library.articles.isEmpty else { return nil }
        return library
    }

    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }
}

struct HelpArticle: Decodable, Identifiable, Hashable {
    let id: String
    /// A `GameSystem` raw value, or nil for General.
    var console: String?
    var keywords: [String]
    var title: [String: String]
    var body: [String: String]

    init(id: String, console: String? = nil, keywords: [String] = [], title: [String: String], body: [String: String]) {
        (self.id, self.console, self.keywords, self.title, self.body) = (id, console, keywords, title, body)
    }

    private enum CodingKeys: String, CodingKey { case id, console, keywords, title, body }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        console = (try? c.decodeIfPresent(String.self, forKey: .console)).flatMap { $0?.isEmpty == false ? $0 : nil }
        keywords = (try? c.decodeIfPresent([String].self, forKey: .keywords)) ?? []
        title = try c.decode([String: String].self, forKey: .title)
        body = (try? c.decodeIfPresent([String: String].self, forKey: .body)) ?? [:]
        guard !title.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .title, in: c, debugDescription: "An article needs a title")
        }
    }

    /// The console the article is about; nil for General (and for consoles this version of Texel doesn't know).
    var system: GameSystem? { console.flatMap(GameSystem.init(rawValue:)) }

    func title(_ lang: String = FeedbackAPI.appLanguage) -> String { Self.pick(title, lang) }
    func body(_ lang: String = FeedbackAPI.appLanguage) -> String { Self.pick(body, lang) }

    /// The app's language ("pt-BR"), then the same language anywhere ("pt"), then English, then whatever there is.
    static func pick(_ texts: [String: String], _ lang: String) -> String {
        if let exact = texts[lang], !exact.isEmpty { return exact }
        let base = lang.split(separator: "-").first.map(String.init) ?? lang
        if let same = texts[base], !same.isEmpty { return same }
        // "zh-Hant" shouldn't fall back to "zh-Hans": only plain-language keys like "pt" match "pt-PT".
        if base != "zh", let near = texts.keys.sorted().first(where: { $0.hasPrefix(base + "-") }), let text = texts[near], !text.isEmpty {
            return text
        }
        if let english = texts["en"], !english.isEmpty { return english }
        return texts.keys.sorted().first.flatMap { texts[$0] } ?? ""
    }
}

/// An article's body: plain text, paragraphs separated by blank lines, and lines starting with "- " as bullets.
enum HelpBody {
    enum Block: Equatable {
        case paragraph(String)
        case bullets([String])
    }

    static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var bullets: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
            if !bullets.isEmpty { blocks.append(.bullets(bullets)); bullets = [] }
        }
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("- ") || line.hasPrefix("• ") {
                if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
                bullets.append(String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            } else if !bullets.isEmpty, raw.hasPrefix("  ") {
                // An indented line continues the bullet above.
                bullets[bullets.count - 1] += " " + line
            } else {
                if !bullets.isEmpty { blocks.append(.bullets(bullets)); bullets = [] }
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }
}

/// The search field: every word typed must appear in the article's title, keywords or body (in the app's language
/// or English), ignoring case and accents. Title matches come first.
enum HelpSearch {
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func words(_ query: String) -> [String] {
        fold(query).split { $0.isWhitespace || $0 == "," }.map(String.init).filter { !$0.isEmpty }
    }

    static func results(_ query: String, in articles: [HelpArticle], lang: String = FeedbackAPI.appLanguage) -> [HelpArticle] {
        let wanted = words(query)
        guard !wanted.isEmpty else { return articles }
        let scored = articles.enumerated().compactMap { index, article -> (score: Int, index: Int, article: HelpArticle)? in
            let title = fold(article.title(lang) + " " + article.title("en"))
            let keywords = fold(article.keywords.joined(separator: " · "))
            let body = fold(article.body(lang) + " " + article.body("en"))
            var score = 0
            for word in wanted {
                if title.contains(word) { score += 4 } else if keywords.contains(word) { score += 3 } else if body.contains(word) { score += 1 } else {
                    return nil
                }
            }
            // The whole query as typed ("error 10") in a keyword or the title ranks first.
            let phrase = fold(query).trimmingCharacters(in: .whitespaces)
            if wanted.count > 1, title.contains(phrase) || keywords.contains(phrase) { score += 6 }
            return (score, index, article)
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }.map(\.article)
    }

    static func matches(_ query: String, _ problem: KnownProblem) -> Bool {
        let haystack = fold(problem.title + " " + (problem.answer ?? ""))
        return words(query).allSatisfy(haystack.contains)
    }
}

/// Loads the articles and the known issues.
@MainActor @Observable
final class HelpStore {
    enum KnownState: Equatable { case loading, loaded, failed(String) }

    nonisolated static let remoteURL = URL(string: "https://intrapixel.com/texel/help.json")!
    nonisolated static let cacheURL = URL.cachesDirectory.appending(path: "help.json")
    nonisolated static let bundledURL = Bundle.main.url(forResource: "help", withExtension: "json")

    private(set) var library: HelpLibrary
    private(set) var known: [KnownProblem] = []
    private(set) var knownState: KnownState = .loading

    let api: FeedbackAPI
    let remoteURL: URL
    let cacheURL: URL
    let session: URLSession

    init(api: FeedbackAPI = .live, session: URLSession = .shared, remoteURL: URL = HelpStore.remoteURL,
         cacheURL: URL = HelpStore.cacheURL, bundledURL: URL? = HelpStore.bundledURL) {
        self.api = api
        self.session = session
        self.remoteURL = remoteURL
        self.cacheURL = cacheURL
        library = Self.local(cacheURL: cacheURL, bundledURL: bundledURL) ?? HelpLibrary(articles: [])
    }

    /// The last good download, or the bundled copy.
    static func local(cacheURL: URL, bundledURL: URL?) -> HelpLibrary? {
        if let data = try? Data(contentsOf: cacheURL), let cached = HelpLibrary.decode(data) { return cached }
        if let bundledURL, let data = try? Data(contentsOf: bundledURL) { return HelpLibrary.decode(data) }
        return nil
    }

    /// Downloads the current articles. Keeps what's shown when that fails or the file doesn't read.
    func refresh() async {
        var request = URLRequest(url: remoteURL, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              let fresh = HelpLibrary.decode(data) else { return }
        library = fresh
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }

    func loadKnown() async {
        if known.isEmpty { knownState = .loading }
        do {
            known = try await api.knownProblems()
            knownState = .loaded
        } catch is CancellationError {
        } catch {
            knownState = .failed((error as? FeedbackError ?? .offline).message)
        }
    }

    struct ArticleGroup: Identifiable, Equatable {
        /// Nil for General.
        let system: GameSystem?
        let articles: [HelpArticle]
        var id: String { system?.rawValue ?? "general" }
    }

    /// Articles by console, in the library's console order, with General first.
    var sections: [ArticleGroup] {
        let general = library.articles.filter { $0.system == nil }
        var result = general.isEmpty ? [] : [ArticleGroup(system: nil, articles: general)]
        for system in GameSystem.allCases {
            let articles = library.articles.filter { $0.system == system }
            if !articles.isEmpty { result.append(ArticleGroup(system: system, articles: articles)) }
        }
        return result
    }
}

// MARK: - Screens

/// Settings › Help and feedback › Help and answers: articles by console, the search field, the known issues and,
/// at the bottom, Report a problem. `articleID` opens straight on that article ("Read more" in a report).
struct HelpView: View {
    @State private var store: HelpStore
    @State private var query = ""
    @State private var opened: HelpArticle?
    private let articleID: String?

    init(articleID: String? = nil, store: HelpStore? = nil) {
        self.articleID = articleID
        _store = State(initialValue: store ?? HelpStore())
    }

    var body: some View {
        List {
            if query.trimmingCharacters(in: .whitespaces).isEmpty { browse } else { results }
            Section {
                NavigationLink { GeneralProblemReport() } label: {
                    Label("Still stuck? Report a problem", systemImage: "ladybug")
                }
                .accessibilityIdentifier("help.report")
            } footer: {
                Text("Your report goes to Texel's developer with the error and a short log, grouped with the same problem from other players.")
            }
        }
        .searchable(text: $query, prompt: Text("Search help"))
        .navigationTitle("Help and answers")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { HelpArticleView(article: $0, store: store) }
        .refreshable { await reload() }
        .task { await reload() }
        .onAppear(perform: openRequested)
        .onChange(of: store.library) { openRequested() }
        .softScrollEdges()
        .accessibilityIdentifier("help.screen")
    }

    @State private var openedRequested = false

    private func openRequested() {
        guard !openedRequested, let articleID, let article = store.library.article(articleID) else { return }
        openedRequested = true
        opened = article
    }

    private func reload() async {
        async let help: Void = store.refresh()
        async let known: Void = store.loadKnown()
        _ = await (help, known)
    }

    @ViewBuilder private var browse: some View {
        ForEach(store.sections) { section in
            Section(section.system?.name ?? String(localized: "General")) {
                ForEach(section.articles) { article in row(article) }
            }
        }
        Section {
            switch store.knownState {
            case .loading where store.known.isEmpty:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading known issues…").foregroundStyle(.secondary)
                }
            case .failed(let message) where store.known.isEmpty:
                VStack(alignment: .leading, spacing: 8) {
                    Text(message).font(.subheadline).foregroundStyle(.secondary)
                    Button { Task { await store.loadKnown() } } label: {
                        Label("Try again", systemImage: "arrow.clockwise").font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .tint(Theme.v)
                }
            default:
                if store.known.isEmpty {
                    Text("No known issues right now.").foregroundStyle(.secondary)
                } else {
                    ForEach(store.known) { problem in knownRow(problem) }
                }
            }
        } header: {
            Text("Known issues")
        }
    }

    @ViewBuilder private var results: some View {
        let articles = HelpSearch.results(query, in: store.library.articles)
        let problems = store.known.filter { HelpSearch.matches(query, $0) }
        if articles.isEmpty && problems.isEmpty {
            Section {
                Text(String(format: "Nothing matches “%@”.".localized, query)).foregroundStyle(.secondary)
            }
        } else {
            if !articles.isEmpty {
                Section("Articles") { ForEach(articles) { row($0) } }
            }
            if !problems.isEmpty {
                Section("Known issues") { ForEach(problems) { knownRow($0) } }
            }
        }
    }

    private func row(_ article: HelpArticle) -> some View {
        Button { opened = article } label: {
            HStack {
                Text(article.title()).foregroundStyle(.primary).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("help.article.\(article.id)")
    }

    private func knownRow(_ problem: KnownProblem) -> some View {
        NavigationLink { KnownProblemView(problem: problem, store: store) } label: {
            VStack(alignment: .leading, spacing: 5) {
                KnownProblemBadge(problem: problem)
                Text(problem.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                if let reports = problem.reports, reports > 1 {
                    Text(String(format: "%lld players reported this".localized, reports))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// One article.
struct HelpArticleView: View {
    let article: HelpArticle
    let store: HelpStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let system = article.system {
                    Text(system.name.uppercased())
                        .font(.custom("Oxanium-Bold", size: 12, relativeTo: .caption))
                        .latinTracking(1.6)
                        .foregroundStyle(Theme.v)
                }
                Text(article.title())
                    .font(Theme.display(26))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                HelpBodyView(text: article.body())
                NavigationLink { GeneralProblemReport(system: article.system) } label: {
                    Label("Still stuck? Report a problem", systemImage: "ladybug")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.v)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                            shape.fill(.white.opacity(0.07)).overlay(shape.strokeBorder(.white.opacity(0.14)))
                        }
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
            }
            .padding(20)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(article.title())
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("help.articleView")
    }
}

/// An article body as paragraphs and bullet lists.
struct HelpBodyView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(HelpBody.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let paragraph):
                    Text(paragraph)
                        .fixedSize(horizontal: false, vertical: true)
                case .bullets(let items):
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Circle().fill(Theme.v).frame(width: 6, height: 6).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                                Text(item).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
        .font(.body)
        .foregroundStyle(Theme.wafer.opacity(0.9))
        .textSelection(.enabled)
    }
}

/// A known issue from the server: its status, the developer's answer and, when there is one, the article.
struct KnownProblemView: View {
    let problem: KnownProblem
    let store: HelpStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                KnownProblemBadge(problem: problem)
                Text(problem.title)
                    .font(Theme.display(24))
                    .fixedSize(horizontal: false, vertical: true)
                if let answer = problem.answer { HelpBodyView(text: answer) }
                if let reports = problem.reports, reports > 1 {
                    Text(String(format: "%lld players reported this".localized, reports))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let faq = problem.faq, let article = store.library.article(faq) {
                    NavigationLink { HelpArticleView(article: article, store: store) } label: {
                        Label("Read more", systemImage: "book").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.v)
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                }
            }
            .padding(20)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(problem.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
