import AuthenticationServices
import Foundation
import Observation
import Security
import StoreKit
import UIKit

/// Texel's Patreon tiers. The server decides the tier from what Patreon says the member is entitled to right now
/// (`currently_entitled_tiers` / `currently_entitled_amount_cents`), so a free trial counts for its own tier only.
enum PatreonTier: String, Codable, CaseIterable, Comparable {
    case supporter, insider, champion

    /// Monthly price in US cents: Supporter $3, Insider $7, Champion $15.
    var cents: Int {
        switch self {
        case .supporter: 300
        case .insider: 700
        case .champion: 1500
        }
    }

    /// The highest tier an entitled amount reaches; nil below Supporter.
    static func from(cents: Int) -> PatreonTier? {
        allCases.sorted { $0.cents > $1.cents }.first { cents >= $0.cents }
    }

    /// Insider and Champion include Texel Pro. Every tier unlocks Texel Labs.
    var unlocksPro: Bool { self >= .insider }

    var title: String {
        switch self {
        case .supporter: "Supporter"
        case .insider: "Insider"
        case .champion: "Champion"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.cents < rhs.cents }
}

/// What the app knows about the player's membership, kept in the Keychain.
struct PatreonRecord: Codable, Equatable {
    /// Issued and signed by Texel's server; the app never sees Patreon's own tokens.
    var token: String
    var active: Bool
    var tier: PatreonTier?
    var trial = false
    /// The last time the server confirmed the membership.
    var verifiedAt: Date
    /// When the server token runs out (the server hands out a fresh one on each check).
    var expires: Date?

    /// Checked again once a week, and trusted offline for 14 days after the last confirmation.
    static let recheckInterval: TimeInterval = 7 * 24 * 3600
    static let offlineGrace: TimeInterval = 14 * 24 * 3600

    func needsRecheck(now: Date) -> Bool { now.timeIntervalSince(verifiedAt) >= Self.recheckInterval }
}

enum PatreonState: Equatable {
    case signedOut
    case active(PatreonTier)
    /// Signed in, but the membership has ended or couldn't be confirmed within the offline grace period.
    case inactive

    static func of(_ record: PatreonRecord?, now: Date) -> PatreonState {
        guard let record else { return .signedOut }
        guard record.active, let tier = record.tier,
              now.timeIntervalSince(record.verifiedAt) < PatreonRecord.offlineGrace else { return .inactive }
        return .active(tier)
    }

    var tier: PatreonTier? { if case .active(let tier) = self { tier } else { nil } }
}

/// The server's answer from `/texel/patreon/verify`.
struct PatreonVerifyResponse: Decodable {
    let active: Bool
    let tier: String?
    /// Unix seconds.
    let expires: Double?
    let cents: Int?
    let trial: Bool?
    /// A renewed token, when the server issued one.
    let token: String?

    var resolvedTier: PatreonTier? {
        tier.flatMap(PatreonTier.init(rawValue:)) ?? cents.flatMap(PatreonTier.from(cents:))
    }

    func record(previousToken: String, now: Date) -> PatreonRecord {
        PatreonRecord(token: token ?? previousToken, active: active && resolvedTier != nil, tier: resolvedTier,
                      trial: trial ?? false, verifiedAt: now, expires: expires.map { Date(timeIntervalSince1970: $0) })
    }
}

/// Where the membership record lives. The Keychain in the app; memory in tests.
protocol PatreonRecordStore {
    func load() -> PatreonRecord?
    func save(_ record: PatreonRecord)
    func clear()
}

struct KeychainPatreonStore: PatreonRecordStore {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.texel.patreon",
         kSecAttrAccount as String: "membership"]
    }

    func load() -> PatreonRecord? {
        var values = query
        values[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(values as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(PatreonRecord.self, from: data)
    }

    func save(_ record: PatreonRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        SecItemDelete(query as CFDictionary)
        var values = query
        values[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        values[kSecValueData as String] = data
        SecItemAdd(values as CFDictionary, nil)
    }

    func clear() { SecItemDelete(query as CFDictionary) }
}

final class MemoryPatreonStore: PatreonRecordStore {
    var record: PatreonRecord?
    init(_ record: PatreonRecord? = nil) { self.record = record }
    func load() -> PatreonRecord? { record }
    func save(_ record: PatreonRecord) { self.record = record }
    func clear() { record = nil }
}

/// Server address and the Patreon page. The server (Tools/patreon-server) holds Patreon's client secret; the app only
/// talks to it. Sign-in shows once Secrets.plist names the server (`PatreonServerURL`) or the Patreon client
/// (`PatreonClientID`), so a build made before the server is live never offers a sign-in that can't work.
enum PatreonConfig {
    static let pageURL = URL(string: "https://www.patreon.com/texelemulator")!
    /// The Supporter tier's free trial on Patreon, in days.
    static let trialDays = 7
    static let defaultServer = URL(string: "https://intrapixel.com")!

    private static let secrets: [String: Any] = {
        guard let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
              let values = NSDictionary(contentsOf: url) as? [String: Any] else { return [:] }
        return values
    }()

    static func server(secrets: [String: Any] = secrets) -> URL {
        guard let value = secrets["PatreonServerURL"] as? String, let url = URL(string: value),
              url.scheme == "https", url.host != nil else { return defaultServer }
        return url
    }

    static func signInConfigured(secrets: [String: Any] = secrets) -> Bool {
        ["PatreonServerURL", "PatreonClientID"].contains { (secrets[$0] as? String)?.isEmpty == false }
    }

    static var startURL: URL { server().appending(path: "texel/patreon/start") }
    static var verifyURL: URL { server().appending(path: "texel/patreon/verify") }
    static var supportersURL: URL { server().appending(path: "texel/supporters.json") }
    static var optInURL: URL { server().appending(path: "texel/supporters/opt-in") }

    /// Apple allows the link to Patreon on the United States storefront only. Everywhere else Texel doesn't mention
    /// Patreon at all; Texel Pro is the way to unlock Labs there.
    static func patreonLinkAllowed(countryCode: String?) -> Bool { countryCode == "USA" }
}

struct PatreonProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message.localized }
}

/// The player's Patreon membership: sign-in through Texel's server, a weekly re-check and 14 days offline.
/// Every tier unlocks Texel Labs; Insider and Champion also unlock Texel Pro (ProStore.patronPro).
@MainActor
@Observable
final class PatreonMembership: NSObject, ASWebAuthenticationPresentationContextProviding {
    /// Active membership as last known, for code outside the views (TexelLabs). Main-thread writes only.
    nonisolated(unsafe) static var patronActive = false

    private(set) var record: PatreonRecord? {
        didSet { Self.patronActive = state.tier != nil }
    }
    /// The App Store country (ISO 3166-1 alpha-3), once StoreKit has answered.
    private(set) var storefrontCountry: String?
    private(set) var signingIn = false
    var message: String?
    var showsName: Bool {
        get { access(keyPath: \.showsName); return UserDefaults.standard.bool(forKey: Self.showNameKey) }
        set { withMutation(keyPath: \.showsName) { UserDefaults.standard.set(newValue, forKey: Self.showNameKey) } }
    }
    static let showNameKey = "patreon.showName"

    @ObservationIgnored private let store: PatreonRecordStore
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var auth: ASWebAuthenticationSession?
    @ObservationIgnored private var storefrontUpdates: Task<Void, Never>?

    init(store: PatreonRecordStore = KeychainPatreonStore(), session: URLSession = .shared) {
        self.store = store
        self.session = session
        record = store.load()
        super.init()
        Self.patronActive = state.tier != nil
    }

    var state: PatreonState { PatreonState.of(record, now: .now) }
    var unlocksLabs: Bool { state.tier != nil }
    var unlocksPro: Bool { state.tier?.unlocksPro == true }
    var showsPatreon: Bool { PatreonConfig.patreonLinkAllowed(countryCode: storefrontCountry) }
    var signInAvailable: Bool { PatreonConfig.signInConfigured() }

    /// Whether the stored membership counts right now, without creating the store. For the launch environment.
    nonisolated static func storedPatronActive(store: PatreonRecordStore = KeychainPatreonStore(), now: Date = .now) -> Bool {
        PatreonState.of(store.load(), now: now).tier != nil
    }

    func start() {
        guard storefrontUpdates == nil else { return }
        #if DEBUG
        // `-patronStorefront USA` pretends to be on that App Store, for screenshots and UI checks.
        if let forced = UserDefaults.standard.string(forKey: "patronStorefront") {
            storefrontCountry = forced
            storefrontUpdates = Task {}
            Task { await refreshIfNeeded() }
            return
        }
        #endif
        storefrontUpdates = Task { [weak self] in
            let current = await Storefront.current
            #if DEBUG
            NSLog("texel-patreon storefront=%@", current?.countryCode ?? "none")
            #endif
            self?.storefrontCountry = current?.countryCode
            for await storefront in Storefront.updates {
                self?.storefrontCountry = storefront.countryCode
            }
        }
        Task { await refreshIfNeeded() }
    }

    /// The weekly re-check. Offline, the last answer stands until the 14 days run out.
    func refreshIfNeeded(now: Date = .now) async {
        guard let record, record.needsRecheck(now: now) else { return }
        await verify(token: record.token, now: now)
    }

    func verify(token: String, now: Date = .now) async {
        var request = URLRequest(url: PatreonConfig.verifyURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return }
        apply(status: http.statusCode, data: data, token: token, now: now)
    }

    /// Applies a server answer. A rejected token ends the membership; other failures keep the last answer.
    func apply(status: Int, data: Data, token: String, now: Date = .now) {
        if status == 401 || status == 403 {
            update(PatreonRecord(token: token, active: false, tier: nil, verifiedAt: now))
            return
        }
        guard (200..<300).contains(status), let answer = try? JSONDecoder().decode(PatreonVerifyResponse.self, from: data) else { return }
        update(answer.record(previousToken: token, now: now))
    }

    private func update(_ new: PatreonRecord) {
        record = new
        store.save(new)
    }

    func signOut() {
        store.clear()
        record = nil
        showsName = false
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    /// Patreon's sign-in page, through Texel's server, which comes back as `texel://patreon?token=…&state=…`.
    func signIn() async {
        guard signInAvailable, !signingIn else { return }
        signingIn = true
        message = nil
        defer { signingIn = false; auth = nil }
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let state = bytes.map { String(format: "%02x", $0) }.joined()
        var parts = URLComponents(url: PatreonConfig.startURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "app_state", value: state)]
        guard let url = parts.url else { return }
        do {
            let callback: URL = try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "texel") { url, error in
                    if let url { continuation.resume(returning: url) } else { continuation.resume(throwing: error ?? CancellationError()) }
                }
                session.presentationContextProvider = self
                auth = session
                if !session.start() { continuation.resume(throwing: PatreonProblem("The sign-in window could not open.")) }
            }
            guard let token = Self.token(from: callback, state: state) else {
                message = "Sign-in was not completed."
                return
            }
            await verify(token: token)
            switch self.state {
            case .active: message = nil
            case .inactive: message = "No active membership was found for this Patreon account."
            case .signedOut: message = "Texel couldn't reach its server. Please try again."
            }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch {
            message = error.localizedDescription
        }
    }

    /// The token from the server's redirect, if it answers this sign-in.
    nonisolated static func token(from callback: URL, state: String) -> String? {
        let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false)
        guard callback.scheme == "texel", parts?.host == "patreon",
              parts?.queryItems?.first(where: { $0.name == "state" })?.value == state,
              let token = parts?.queryItems?.first(where: { $0.name == "token" })?.value, !token.isEmpty else { return nil }
        return token
    }

    /// Adds or removes the patron's name from Settings › Supporters. Opt-in only.
    func setShowsName(_ show: Bool) async {
        guard let record, state.tier != nil else { return }
        var request = URLRequest(url: PatreonConfig.optInURL)
        request.httpMethod = "POST"
        request.setValue("Bearer \(record.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["show": show])
        if let (_, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode) {
            showsName = show
        } else {
            message = "Texel couldn't reach its server. Please try again."
        }
    }
}
