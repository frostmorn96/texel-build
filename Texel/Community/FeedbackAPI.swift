import Foundation
import Security

/// Texel's community feedback service (`Tools/feedback-server/worker.js`, at intrapixel.com/texel/api): game reports,
/// what other players reported for a game, feature ideas with votes, and problem reports grouped by error. Every call
/// can fail (offline, the server down or not deployed yet), so each screen that uses it shows a message and "Try again"
/// instead of an empty space.
struct FeedbackAPI {
    static let defaultBaseURL = URL(string: "https://intrapixel.com")!
    /// The public page with the same ideas and reports, for the Share button.
    static let shareURL = URL(string: "https://intrapixel.com/texel/feedback")!

    var baseURL: URL
    var session: URLSession
    /// This install's anonymous ID (`VoterID`): one vote per idea, and the ideas this player already voted for.
    var voter: String

    init(baseURL: URL = FeedbackAPI.defaultBaseURL, session: URLSession = .shared, voter: String) {
        self.baseURL = baseURL
        self.session = session
        self.voter = voter
    }

    /// The service the app uses. Debug builds take `-feedbackBaseURL http://localhost:8787` to talk to a local copy.
    static var live: FeedbackAPI {
        var base = defaultBaseURL
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-feedbackBaseURL"), at + 1 < arguments.count, let url = URL(string: arguments[at + 1]) {
            base = url
        }
        #endif
        return FeedbackAPI(baseURL: base, voter: VoterID.shared.value)
    }

    // MARK: Game reports

    /// Sends a report; returns its number on the server.
    @discardableResult
    func send(_ report: GameReport) async throws -> Int {
        struct Reply: Decodable { let id: Int? }
        let reply: Reply = try await call("POST", "/texel/api/reports", body: report)
        return reply.id ?? 0
    }

    /// What players reported for a game, matched by its ID or its title. Nil when nobody has reported it yet.
    func summary(system: GameSystem, id: String?, title: String) async throws -> CommunityGameSummary? {
        struct Reply: Decodable { let game: CommunityGameSummary? }
        var query = [URLQueryItem(name: "console", value: system.rawValue)]
        if let id, !id.isEmpty { query.append(URLQueryItem(name: "id", value: id)) }
        query.append(URLQueryItem(name: "title", value: title))
        let reply: Reply = try await call("GET", "/texel/api/reports/game", query: query)
        return reply.game.flatMap { $0.total > 0 ? $0 : nil }
    }

    // MARK: Ideas

    enum Sort: String, CaseIterable, Identifiable {
        case trending, top, new
        var id: String { rawValue }
        var title: String {
            switch self {
            case .trending: "Trending"
            case .top: "Top"
            case .new: "New"
            }
        }
    }

    /// The reviewed ideas, with `voted` set for the ones this install voted for.
    func ideas(sort: Sort) async throws -> [Idea] {
        struct Reply: Decodable { let ideas: [Idea] }
        let reply: Reply = try await call("GET", "/texel/api/ideas", query: [
            URLQueryItem(name: "sort", value: sort.rawValue), URLQueryItem(name: "voter", value: voter),
        ])
        return reply.ideas
    }

    /// Suggests an idea. It waits for the developer's review before it's listed; the author's vote is already on it.
    @discardableResult
    func suggest(title: String, body: String) async throws -> Int {
        struct Request: Encodable {
            let title: String; let body: String?; let voter: String; let source = "app"; var platform = FeedbackAPI.platform; let lang: String
        }
        struct Reply: Decodable { let id: Int? }
        let details = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let reply: Reply = try await call("POST", "/texel/api/ideas", body: Request(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines), body: details.isEmpty ? nil : details,
            voter: voter, lang: FeedbackAPI.appLanguage))
        return reply.id ?? 0
    }

    struct VoteResult: Decodable, Equatable {
        let votes: Int
        let voted: Bool
    }

    /// Adds (`on`) or takes back this install's vote.
    func vote(_ idea: Int, on: Bool) async throws -> VoteResult {
        struct Request: Encodable { let voter: String }
        return try await call(on ? "POST" : "DELETE", "/texel/api/ideas/\(idea)/vote", body: Request(voter: voter))
    }

    // MARK: Menu music vote

    /// The vote on which piece of menu music should be Texel's default: votes per piece, and this install's vote.
    func musicVotes() async throws -> MusicVotes {
        try await call("GET", "/texel/api/music/votes", query: [URLQueryItem(name: "voter", value: voter)])
    }

    /// Votes for `track`, or moves this install's vote to it. Returns the new count.
    func voteMusic(_ track: MenuTrack) async throws -> MusicVotes {
        struct Request: Encodable { let voter: String; let track: String; let source = "app"; var platform = FeedbackAPI.platform }
        return try await call("POST", "/texel/api/music/vote", body: Request(voter: voter, track: track.rawValue))
    }

    // MARK: Problem reports

    /// The server's answer for an error, if the developer wrote one, and how many players reported it. Nothing is
    /// stored: this runs as soon as the report screen opens, before the player decides to send.
    func checkProblem(console: String, message: String, lang: String = FeedbackAPI.appLanguage) async throws -> ProblemCheck {
        struct Request: Encodable { let console: String; let message: String; let lang: String }
        return try await call("POST", "/texel/api/problems/check", body: Request(
            console: console, message: String(message.prefix(ProblemReport.messageLimit)), lang: lang))
    }

    /// Sends a problem report. The server files it with the same error from other players.
    @discardableResult
    func sendProblem(_ report: ProblemReport) async throws -> ProblemReceipt {
        try await call("POST", "/texel/api/problems", body: report)
    }

    /// Problems the developer answered, most reported first, for Help and answers.
    func knownProblems(lang: String = FeedbackAPI.appLanguage) async throws -> [KnownProblem] {
        struct Reply: Decodable { let problems: [KnownProblem] }
        let reply: Reply = try await call("GET", "/texel/api/problems/known", query: [URLQueryItem(name: "lang", value: lang)])
        return reply.problems
    }

    // MARK: Plumbing

    /// "mac" when the iPhone and iPad app runs on a Mac, otherwise "ios": the admin page shows where reports come from.
    static var platform: String { ProcessInfo.processInfo.isiOSAppOnMac ? "mac" : "ios" }

    /// The language Texel's screens are shown in ("es", "pt-BR"), sent with reports and ideas.
    static var appLanguage: String { Bundle.main.preferredLocalizations.first ?? "en" }

    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) -> URLRequest {
        var parts = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func call<Reply: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = []) async throws -> Reply {
        try await perform(request(method, path, query: query))
    }

    private func call<Reply: Decodable, Body: Encodable>(_ method: String, _ path: String, body: Body) async throws -> Reply {
        try await perform(request(method, path, body: try JSONEncoder().encode(body)))
    }

    private func perform<Reply: Decodable>(_ request: URLRequest) async throws -> Reply {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw FeedbackError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw FeedbackError.server(status: status, message: message)
        }
        do {
            return try JSONDecoder().decode(Reply.self, from: data)
        } catch {
            throw FeedbackError.unreadable
        }
    }
}

enum FeedbackError: Error, Equatable {
    case offline
    case server(status: Int, message: String?)
    case unreadable

    /// What the player reads. The server's own messages are English only, so they aren't shown.
    var message: String {
        switch self {
        case .offline:
            "Texel couldn't reach the server. Check your connection and try again.".localized
        case .server(429, _):
            "You've reached today's limit. Try again tomorrow.".localized
        case .server, .unreadable:
            "The feedback server isn't answering right now. Try again in a moment.".localized
        }
    }
}

// MARK: - Models

/// The menu music vote as the server counts it.
struct MusicVotes: Decodable, Equatable {
    /// Votes by piece (`MenuTrack.rawValue`).
    var tracks: [String: Int]
    var total: Int
    /// The piece this install voted for.
    var voted: String?

    func votes(for track: MenuTrack) -> Int { tracks[track.rawValue] ?? 0 }
    var mine: MenuTrack? { voted.flatMap(MenuTrack.init(rawValue:)) }
    /// A piece's share of the votes, 0 to 1 (0 while nobody has voted).
    func share(of track: MenuTrack) -> Double { total > 0 ? Double(votes(for: track)) / Double(total) : 0 }
}

/// One player's answer to "How does it run?", as the server stores it.
struct GameReport: Encodable, Equatable {
    var game: String
    var console: String
    var gameId: String?
    var rating: String
    var fps: Double?
    var fpsLow: Double?
    var device: String
    var os: String
    var texel: String
    var notes: String?
    var source = "app"
    var platform = FeedbackAPI.platform
    var lang: String
    var voter: String
}

/// An error a player hit, as `POST /texel/api/problems` takes it. Built by `ProblemReportContext.report(...)`.
struct ProblemReport: Encodable, Equatable {
    static let messageLimit = 500
    static let logLimit = 20_000
    static let noteLimit = 2000

    /// A `GameSystem` raw value, or "other".
    var console: String
    /// The error text, grouped on the server with the same error from other players.
    var message: String
    var game: String?
    var gameId: String?
    /// The last lines of Texel's log, without personal details (`ProblemLog`).
    var log: String?
    var note: String?
    var device: String
    var os: String
    var texel: String
    var lang: String
    var platform = FeedbackAPI.platform
    var source = "app"
    var voter: String
}

/// A problem the developer recognized, with the public answer when there is one.
struct KnownProblem: Decodable, Equatable, Identifiable {
    enum Status: String, Decodable {
        case new, known, fixing, fixed, notSupported = "not_supported", other

        init(from decoder: Decoder) throws {
            self = Status(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    let id: Int
    var console: String?
    var title: String
    var status: Status
    var answer: String?
    /// The id of the help article that explains it (`HelpArticle.id`).
    var faq: String?
    /// The Texel version that fixes it.
    var fixedIn: String?
    /// Only in the Known issues list.
    var reports: Int?

    init(id: Int, console: String? = nil, title: String, status: Status, answer: String? = nil, faq: String? = nil,
         fixedIn: String? = nil, reports: Int? = nil) {
        (self.id, self.console, self.title, self.status, self.answer, self.faq, self.fixedIn, self.reports) =
            (id, console, title, status, answer, faq, fixedIn, reports)
    }

    private enum CodingKeys: String, CodingKey { case id, console, title, status, answer, faq, fixedIn, reports }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        console = try? c.decodeIfPresent(String.self, forKey: .console)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        status = (try? c.decode(Status.self, forKey: .status)) ?? .other
        answer = (try? c.decodeIfPresent(String.self, forKey: .answer)).flatMap { $0?.isEmpty == false ? $0 : nil }
        faq = (try? c.decodeIfPresent(String.self, forKey: .faq)).flatMap { $0?.isEmpty == false ? $0 : nil }
        fixedIn = (try? c.decodeIfPresent(String.self, forKey: .fixedIn)).flatMap { $0?.isEmpty == false ? $0 : nil }
        reports = (try? c.decodeIfPresent(Double.self, forKey: .reports)).flatMap { $0.map(Int.init) }
    }

    /// The badge: Known, Being fixed, Fixed in 1.0.6, Not supported yet.
    var badge: String {
        switch status {
        case .fixing: "Being fixed".localized
        case .fixed: fixedIn.map { String(format: "Fixed in %@".localized, $0) } ?? "Fixed".localized
        case .notSupported: "Not supported yet".localized
        case .known, .new, .other: "Known".localized
        }
    }
}

/// `POST /texel/api/problems/check`.
struct ProblemCheck: Decodable, Equatable {
    var known: KnownProblem?
    var reports: Int

    init(known: KnownProblem?, reports: Int) { (self.known, self.reports) = (known, reports) }

    private enum CodingKeys: String, CodingKey { case known, reports }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        known = try? c.decodeIfPresent(KnownProblem.self, forKey: .known)
        reports = (try? c.decodeIfPresent(Double.self, forKey: .reports)).flatMap { $0.map(Int.init) } ?? 0
    }
}

/// The server's reply to a sent report: its number, and how many players reported the same problem.
struct ProblemReceipt: Decodable, Equatable {
    var id: Int
    var reports: Int
    var group: KnownProblem?

    init(id: Int, reports: Int, group: KnownProblem? = nil) { (self.id, self.reports, self.group) = (id, reports, group) }

    private enum CodingKeys: String, CodingKey { case id, reports, group }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(Int.self, forKey: .id)) ?? 0
        reports = (try? c.decodeIfPresent(Double.self, forKey: .reports)).flatMap { $0.map(Int.init) } ?? 1
        group = try? c.decodeIfPresent(KnownProblem.self, forKey: .group)
    }
}

/// Ratings other players sent for a game.
struct CommunityGameSummary: Decodable, Equatable {
    var total: Int
    var great: Int
    var playable: Int
    var broken: Int
    /// The average frame rate of the reports that ran, when any gave one.
    var fps: Double?

    init(total: Int, great: Int, playable: Int, broken: Int, fps: Double?) {
        (self.total, self.great, self.playable, self.broken, self.fps) = (total, great, playable, broken, fps)
    }

    private enum CodingKeys: String, CodingKey { case total, great, playable, broken, fps }

    // SQLite sums can arrive as 9 or 9.0, and as null when there are no rows.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func count(_ key: CodingKeys) -> Int { (try? c.decodeIfPresent(Double.self, forKey: key)).map { Int($0) } ?? 0 }
        total = count(.total)
        great = count(.great)
        playable = count(.playable)
        broken = count(.broken)
        fps = try? c.decodeIfPresent(Double.self, forKey: .fps)
    }

    /// "9 great · 2 playable · 1 doesn't work · about 48 fps", leaving out what's zero.
    var detail: String {
        var parts: [String] = []
        if great > 0 { parts.append(String(format: "%lld great".localized, great)) }
        if playable > 0 { parts.append(String(format: "%lld playable".localized, playable)) }
        if broken > 0 { parts.append(String(format: "%lld doesn't work".localized, broken)) }
        if let fps, fps >= 1 { parts.append(String(format: "about %lld fps".localized, Int(fps.rounded()))) }
        return parts.joined(separator: " · ")
    }
}

/// A feature idea on the public board.
struct Idea: Decodable, Identifiable, Equatable {
    enum Status: String, Decodable {
        case open, planned, inProgress = "in_progress", done, declined, other

        init(from decoder: Decoder) throws {
            self = Status(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }

        /// The badge on the row. Open ideas have none.
        var badge: String? {
            switch self {
            case .planned: "Planned"
            case .inProgress: "In progress"
            case .done: "Done"
            case .declined: "Not planned"
            case .open, .other: nil
            }
        }

        /// Only ideas still being decided or worked on take votes.
        var takesVotes: Bool { self == .open || self == .planned || self == .inProgress }
    }

    let id: Int
    var title: String
    var body: String?
    var status: Status
    /// The developer's answer, when there is one.
    var response: String?
    var votes: Int
    var voted: Bool

    init(id: Int, title: String, body: String? = nil, status: Status = .open, response: String? = nil, votes: Int = 0, voted: Bool = false) {
        (self.id, self.title, self.body, self.status, self.response, self.votes, self.voted) = (id, title, body, status, response, votes, voted)
    }

    private enum CodingKeys: String, CodingKey { case id, title, body, status, response, votes, voted }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        body = try c.decodeIfPresent(String.self, forKey: .body)
        status = (try? c.decode(Status.self, forKey: .status)) ?? .other
        response = try c.decodeIfPresent(String.self, forKey: .response)
        votes = (try? c.decodeIfPresent(Int.self, forKey: .votes)) ?? 0
        // SQLite booleans can come back as 0 and 1.
        if let flag = try? c.decodeIfPresent(Bool.self, forKey: .voted) {
            voted = flag
        } else {
            voted = ((try? c.decodeIfPresent(Int.self, forKey: .voted)) ?? 0) != 0
        }
    }
}

// MARK: - Similar ideas

/// Finds existing ideas that look like the one being typed, so a player can vote for it instead of posting it twice.
/// Plain word overlap: no language model, no server call.
enum IdeaMatcher {
    /// Words too common in ideas to say anything about them.
    static let ignored: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "can", "could", "do", "for", "from", "have", "i", "if", "in",
        "is", "it", "its", "me", "my", "of", "on", "or", "so", "that", "the", "this", "to", "we", "when", "with", "would",
        "you", "your", "add", "adding", "allow", "please", "support", "option", "feature", "texel", "app", "able", "make",
        "more", "new", "like", "want", "use", "using", "also", "way", "some", "all", "any", "there",
    ]

    /// The idea's meaningful words, lowercased without accents, with a plural "s" taken off.
    static func words(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let pieces = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(pieces.compactMap { word in
            guard word.count >= 2, !ignored.contains(word) else { return nil }
            if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
            return word
        })
    }

    /// Up to `limit` ideas sharing words with the draft: words in an idea's title count twice its body's.
    /// One shared title word is enough; body words alone need two.
    static func similar(title: String, body: String = "", in ideas: [Idea], limit: Int = 3) -> [Idea] {
        let wanted = words(title).union(words(body))
        guard !wanted.isEmpty else { return [] }
        let scored = ideas.enumerated().compactMap { index, idea -> (score: Int, index: Int, idea: Idea)? in
            let inTitle = wanted.intersection(words(idea.title)).count
            let inBody = wanted.subtracting(words(idea.title)).intersection(words(idea.body ?? "")).count
            let score = inTitle * 2 + inBody
            return score >= 2 ? (score, index, idea) : nil
        }
        return scored.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.idea.votes != b.idea.votes { return a.idea.votes > b.idea.votes }
            return a.index < b.index
        }
        .prefix(limit).map(\.idea)
    }
}

// MARK: - Voter ID

/// An anonymous ID made once per install, so the server can count one vote per idea and mark the ones already voted
/// for. Kept in the Keychain (it survives a reinstall), with a UserDefaults copy for when the Keychain can't be used.
/// It says nothing about the player: it's a random UUID, never tied to an account.
final class VoterID: @unchecked Sendable {
    static let shared = VoterID()

    let service: String
    let account = "voter"
    private let defaults: UserDefaults
    private let defaultsKey = "feedback.voterID"
    private let lock = NSLock()
    private var cached: String?

    init(service: String = "app.texel.emulator.feedback", defaults: UserDefaults = .standard) {
        self.service = service
        self.defaults = defaults
    }

    var value: String {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let stored = readKeychain().flatMap(Self.valid)
        let id = stored ?? defaults.string(forKey: defaultsKey).flatMap(Self.valid) ?? UUID().uuidString
        if stored == nil { saveKeychain(id) }
        defaults.set(id, forKey: defaultsKey)
        cached = id
        return id
    }

    /// The server's rule: 16 to 64 letters, digits and hyphens.
    static func valid(_ id: String) -> String? {
        id.range(of: "^[A-Za-z0-9-]{16,64}$", options: .regularExpression) != nil ? id : nil
    }

    /// Forgets the ID everywhere (tests).
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        cached = nil
        SecItemDelete(query as CFDictionary)
        defaults.removeObject(forKey: defaultsKey)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private func readKeychain() -> String? {
        var values = query
        values[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(values as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func saveKeychain(_ id: String) {
        SecItemDelete(query as CFDictionary)
        var values = query
        values[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        values[kSecValueData as String] = Data(id.utf8)
        SecItemAdd(values as CFDictionary, nil)
    }
}
