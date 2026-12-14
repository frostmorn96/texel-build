import Foundation
import Observation
import Security
import UIKit

// RetroAchievements (retroachievements.org), through rcheevos' rc_client: the account, the game being played, unlock
// notices, and each game's list for its page. The memory reads and per-frame calls are in TexelCheevos.c.

extension GameSystem {
    /// RetroAchievements' console id, for the consoles Texel tracks achievements on. Left out for now: PS2 (RetroAchievements
    /// approves only standalone PS2 emulators, and Play! exposes no memory), GameCube and Wii (RetroAchievements lists the
    /// libretro Dolphin core as unsupported), 3DS, Vita, Wii U and Switch (RetroAchievements' emulator list has none
    /// of them, and the Vita, Wii U and Switch engines expose no memory to read), and Dreamcast (its core isn't shipped).
    var retroAchievementsConsole: UInt32? {
        switch self {
        case .nes: UInt32(RC_CONSOLE_NINTENDO)
        case .snes: UInt32(RC_CONSOLE_SUPER_NINTENDO)
        case .gb: UInt32(RC_CONSOLE_GAMEBOY)
        case .gbc: UInt32(RC_CONSOLE_GAMEBOY_COLOR)
        case .gba: UInt32(RC_CONSOLE_GAMEBOY_ADVANCE)
        case .genesis: UInt32(RC_CONSOLE_MEGA_DRIVE)
        case .n64: UInt32(RC_CONSOLE_NINTENDO_64)
        case .ps1: UInt32(RC_CONSOLE_PLAYSTATION)
        case .nds: UInt32(RC_CONSOLE_NINTENDO_DS)
        case .psp: UInt32(RC_CONSOLE_PSP)
        default: nil
        }
    }

    var supportsRetroAchievements: Bool { retroAchievementsConsole != nil }
}

/// The RetroAchievements login kept between launches: the user name and the token the server returned. The password
/// is never stored.
enum RetroAchievementsCredentials {
    struct Login: Codable, Equatable {
        let username: String
        let token: String
    }

    private static let service = "app.texel.retroachievements"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "login"]
    }

    static func save(_ login: Login) throws {
        forget()
        var values = query
        values[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        values[kSecValueData as String] = try JSONEncoder().encode(login)
        guard SecItemAdd(values as CFDictionary, nil) == errSecSuccess else {
            throw RetroAchievementsError("The account could not be saved in Keychain.")
        }
    }

    static func read() -> Login? {
        var values = query
        values[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(values as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Login.self, from: data)
    }

    static func forget() { SecItemDelete(query as CFDictionary) }
}

struct RetroAchievementsError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message.localized }
}

/// A notice shown over the game: an unlock with its badge, the game's progress when it loads, a measured goal.
struct AchievementToast: Identifiable, Equatable {
    enum Kind: Equatable { case unlocked, mastered, game, info, progress }
    let id = UUID()
    let kind: Kind
    let title: String
    var detail: String?
    var badge: URL?
    var points: Int = 0
}

/// One achievement on the game page.
struct AchievementEntry: Identifiable, Equatable {
    let id: UInt32
    let title: String
    let description: String
    let points: Int
    let badge: URL?
    let lockedBadge: URL?
    var unlocked: Bool
}

/// A game's achievements as RetroAchievements knows them, for the game page.
struct GameAchievements: Equatable {
    let gameID: UInt32
    let title: String
    var achievements: [AchievementEntry]
    var unlockedCount: Int { achievements.filter(\.unlocked).count }
    var points: Int { achievements.map(\.points).reduce(0, +) }
    var unlockedPoints: Int { achievements.filter(\.unlocked).map(\.points).reduce(0, +) }
}

@MainActor
@Observable
final class RetroAchievements {
    static let shared = RetroAchievements()

    /// RetroAchievements only counts hardcore unlocks from emulators it has approved (it turns the others into softcore
    /// unlocks). Texel isn't approved yet, so hardcore can't be turned on. `-cheevosHardcoreApproved YES` lets a Debug
    /// build test the hardcore restrictions.
    static var hardcoreApproved: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "cheevosHardcoreApproved")
        #else
        return false
        #endif
    }

    struct User: Equatable {
        let username: String
        let displayName: String
        let score: Int
        let softcoreScore: Int
        let avatar: URL?
    }

    private(set) var user: User?
    /// The saved account while its token is being checked or the phone is offline.
    private(set) var savedUsername: String? = RetroAchievementsCredentials.read()?.username
    private(set) var isSigningIn = false
    private(set) var signInError: String?
    var hardcorePreference: Bool {
        didSet { UserDefaults.standard.set(hardcorePreference, forKey: Self.hardcoreKey) }
    }

    /// True while the running game is in hardcore mode: no loading saves, rewind, cheats or slow motion.
    private(set) var hardcoreActive = false {
        didSet { texel_cheevos_set_hardcore(hardcoreActive) }
    }
    /// The running game's notices, oldest first; the first is on screen.
    private(set) var toasts: [AchievementToast] = []
    /// A measured goal's progress ("12/50"), while the game reports it.
    private(set) var progress: AchievementToast?
    /// The game page's lists, by library id.
    private(set) var gameLists: [UUID: GameAchievements] = [:]
    private(set) var gameListErrors: [UUID: String] = [:]

    var isSignedIn: Bool { user != nil }
    var hasAccount: Bool { user != nil || savedUsername != nil }

    private static let hardcoreKey = "retroachievements.hardcore"
    private weak var session: EmulatorSession?
    private var playing: Game?
    private var generation = 0
    private var playingFile: URL?
    private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var restoring: Task<Void, Never>?

    private init() {
        hardcorePreference = UserDefaults.standard.bool(forKey: Self.hardcoreKey)
    }

    // MARK: rc_client

    private var client: OpaquePointer {
        let created = texel_cheevos_client(serverCall)!
        if !Self.handlerInstalled {
            Self.handlerInstalled = true
            rc_client_set_event_handler(created, eventHandler)
            #if DEBUG
            rc_client_enable_logging(created, Int32(RC_CLIENT_LOG_LEVEL_INFO), { message, _ in
                if let message { NSLog("texel-cheevos %@", String(cString: message)) }
            })
            #endif
        }
        return created
    }
    private static var handlerInstalled = false

    /// "Texel/1.0.5 (iOS 27.1) mgba_libretro/0.10.5 rcheevos/12.5": the app, the core playing (if any) and rcheevos.
    nonisolated static func userAgent(core: String = "") -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        var clause = [CChar](repeating: 0, count: 64)
        rc_client_get_user_agent_clause(nil, &clause, clause.count)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let system = "iOS \(os.majorVersion).\(os.minorVersion)" + (os.patchVersion > 0 ? ".\(os.patchVersion)" : "")
        return ["Texel/\(version) (\(system))", core, String(cString: clause)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Account

    /// At launch: signs in again with the saved token. Offline, the account stays and sign-in is retried with the next game.
    func restoreSession() {
        guard user == nil, restoring == nil, let saved = RetroAchievementsCredentials.read() else { return }
        restoring = Task {
            defer { restoring = nil }
            let result = await login(username: saved.username, secret: saved.token, isToken: true)
            if case .failure(let code) = result, code == Int32(RC_INVALID_CREDENTIALS) || code == Int32(RC_EXPIRED_TOKEN) {
                RetroAchievementsCredentials.forget()
                savedUsername = nil
                signInError = "Your RetroAchievements sign-in expired. Sign in again."
            }
        }
    }

    func signIn(username: String, password: String) async {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !password.isEmpty else { return }
        signInError = nil
        isSigningIn = true
        defer { isSigningIn = false }
        if case .failure(let code) = await login(username: name, secret: password, isToken: false) {
            signInError = code == Int32(RC_INVALID_CREDENTIALS)
                ? "The user name or password is incorrect."
                : "Couldn't reach RetroAchievements. Check the connection and try again."
        }
    }

    func signOut() {
        if let session, playing != nil { endGame(session: session) }
        rc_client_logout(client)
        RetroAchievementsCredentials.forget()
        user = nil
        savedUsername = nil
        gameLists = [:]
        gameListErrors = [:]
    }

    private enum LoginResult { case success, failure(Int32) }

    private func login(username: String, secret: String, isToken: Bool) async -> LoginResult {
        let client = client
        let code: Int32 = await withCheckedContinuation { continuation in
            let box = Unmanaged.passRetained(ContinuationBox(continuation)).toOpaque()
            let callback: rc_client_callback_t = { result, _, _, userdata in
                guard let userdata else { return }
                Unmanaged<ContinuationBox>.fromOpaque(userdata).takeRetainedValue().continuation.resume(returning: result)
            }
            if isToken {
                rc_client_begin_login_with_token(client, username, secret, callback, box)
            } else {
                rc_client_begin_login_with_password(client, username, secret, callback, box)
            }
        }
        guard code == Int32(RC_OK), let info = rc_client_get_user_info(client)?.pointee else { return .failure(code) }
        let token = info.token.map { String(cString: $0) } ?? ""
        let name = info.username.map { String(cString: $0) } ?? username
        if !token.isEmpty { try? RetroAchievementsCredentials.save(.init(username: name, token: token)) }
        savedUsername = name
        signInError = nil
        user = User(username: name, displayName: info.display_name.map { String(cString: $0) } ?? name,
                    score: Int(info.score), softcoreScore: Int(info.score_softcore),
                    avatar: info.avatar_url.flatMap { URL(string: String(cString: $0)) })
        return .success
    }

    // MARK: The game being played

    /// Called by the session right after the core loaded the game, before its first frame. Returns true when the game
    /// plays in hardcore mode. Does nothing (and costs nothing per frame) without a RetroAchievements account.
    func beginGame(_ game: Game, file: URL, session: EmulatorSession, core: LibretroCore) -> Bool {
        // Only a game still marked as playing is ended here: detaching now would drop the memory map the core just
        // reported while loading.
        if playing != nil, let previous = self.session { endGame(session: previous) }
        hardcoreActive = false
        guard let console = game.system.retroAchievementsConsole, let login = RetroAchievementsCredentials.read() else { return false }
        let client = client
        let library = core.libraryInfo
        if let library, !texel_cheevos_system_allowed(library.name, console) { return false }
        Self.activeCoreClause = library.map { "\(core.kind.rawValue)/\($0.version.replacingOccurrences(of: " ", with: "-"))" }
            ?? core.kind.rawValue
        generation += 1
        let current = generation
        self.session = session
        playing = game
        playingFile = file
        toasts = []
        progress = nil

        var hardcore = hardcorePreference && Self.hardcoreApproved
        if hardcore, let library, let setting = texel_cheevos_disallowed_setting(library.name, { key in
            guard let key else { return nil }
            return LibretroHost.options.pointer(for: String(cString: key))
        }) {
            hardcore = false
            show(AchievementToast(kind: .info, title: "Hardcore is off for this game".localized,
                                  detail: String(format: "The core setting %@ isn't allowed in hardcore.".localized, String(cString: setting))))
        }
        rc_client_set_hardcore_enabled(client, hardcore ? 1 : 0)
        hardcoreActive = hardcore
        texel_cheevos_attach_core(core.getMemoryData, core.getMemorySize, console)
        texel_cheevos_set_active(true)

        if user == nil, restoring == nil {
            // Offline at launch: try the saved token again; rc_client holds the game load until sign-in finishes.
            restoring = Task {
                defer { restoring = nil }
                _ = await self.login(username: login.username, secret: login.token, isToken: true)
            }
        }
        Task {
            guard let hash = await Self.hash(of: game, file: file) else {
                finishLoad(generation: current, code: Int32(RC_NO_GAME_LOADED), message: nil)
                return
            }
            guard current == generation else { return }
            let box = Unmanaged.passRetained(LoadBox(generation: current)).toOpaque()
            rc_client_begin_load_game(client, hash, { result, message, _, userdata in
                guard let userdata else { return }
                let generation = Unmanaged<LoadBox>.fromOpaque(userdata).takeRetainedValue().generation
                let text = message.map { String(cString: $0) }
                DispatchQueue.main.async { RetroAchievements.shared.finishLoad(generation: generation, code: result, message: text) }
            }, box)
        }
        return hardcore
    }

    private func finishLoad(generation current: Int, code: Int32, message: String?) {
        guard current == generation, playing != nil else { return }
        guard code == Int32(RC_OK), let info = rc_client_get_game_info(client)?.pointee else {
            #if DEBUG
            NSLog("texel-cheevos game not loaded: %d %@", code, message ?? "")
            #endif
            guard code != Int32(RC_ABORTED) else { return }
            // Nothing to track: the per-frame call goes back to returning at once.
            texel_cheevos_set_active(false)
            dropHardcore()
            if code == Int32(RC_NO_GAME_LOADED) {
                show(AchievementToast(kind: .info, title: "RetroAchievements".localized,
                                      detail: "This game file isn't one RetroAchievements recognizes.".localized))
            } else {
                show(AchievementToast(kind: .info, title: "RetroAchievements".localized,
                                      detail: "Achievements couldn't load. Check the connection.".localized))
            }
            return
        }
        var summary = rc_client_user_game_summary_t()
        rc_client_get_user_game_summary(client, &summary)
        let title = info.title.map { String(cString: $0) } ?? playing?.title ?? ""
        var image = [CChar](repeating: 0, count: 256)
        let badge = rc_client_game_get_image_url(rc_client_get_game_info(client), &image, image.count) == Int32(RC_OK)
            ? URL(string: String(cString: image)) : nil
        if summary.num_core_achievements == 0 {
            // Nothing to earn: the guide asks for hardcore off for such games, so saves and rewind work.
            dropHardcore()
            show(AchievementToast(kind: .game, title: title, detail: "This game has no achievements yet.".localized, badge: badge))
            return
        }
        let mode = hardcoreActive ? "Hardcore".localized : "Softcore".localized
        let detail = String(format: "%lld of %lld achievements · %@".localized,
                            Int(summary.num_unlocked_achievements), Int(summary.num_core_achievements), mode)
        show(AchievementToast(kind: .game, title: title, detail: detail, badge: badge))
        if let playing, let playingFile { refreshList(for: playing, file: playingFile, force: true) }
    }

    private func dropHardcore() {
        guard hardcoreActive else { return }
        hardcoreActive = false
        rc_client_set_hardcore_enabled(client, 0)
        // Cheats were held back for hardcore; the game has none to protect, so they apply now.
        if let session, let playing, playing.system.cheatDirectory != nil { session.applyCheats(GameCheat.saved(for: playing.id)) }
    }

    /// Called by the session as the game stops, with the core not running a frame.
    func endGame(session: EmulatorSession) {
        guard self.session === session || self.session == nil else { return }
        texel_cheevos_set_active(false)
        if playing != nil {
            rc_client_unload_game(client)
            if let playing, let playingFile { refreshList(for: playing, file: playingFile, force: true) }
        }
        texel_cheevos_detach_core()
        generation += 1
        playing = nil
        playingFile = nil
        Self.activeCoreClause = ""
        self.session = nil
        hardcoreActive = false
        progress = nil
        toastTask?.cancel()
        toasts = []
    }

    /// In hardcore, a pause right after the last one is refused, so pausing can't stand in for slow motion. Returns the
    /// frames to play first, or nil when the game may pause.
    func framesBeforePause() -> Int? {
        guard hardcoreActive, playing != nil else { return nil }
        var frames: UInt32 = 0
        return rc_client_can_pause(client, &frames) != 0 ? nil : Int(frames)
    }

    // MARK: Events (rc_client calls these on the emulation thread or a network thread)

    fileprivate func handle(_ event: CopiedEvent) {
        switch event.type {
        case UInt32(RC_CLIENT_EVENT_ACHIEVEMENT_TRIGGERED):
            show(AchievementToast(kind: .unlocked, title: event.title, detail: event.detail, badge: event.badge, points: event.points))
            progress = nil
            if let playing { markUnlocked(event.id, in: playing) }
        case UInt32(RC_CLIENT_EVENT_GAME_COMPLETED):
            let title = hardcoreActive ? "Mastered".localized : "Completed".localized
            show(AchievementToast(kind: .mastered, title: title, detail: playing?.displayTitle, badge: nil))
        case UInt32(RC_CLIENT_EVENT_ACHIEVEMENT_PROGRESS_INDICATOR_SHOW), UInt32(RC_CLIENT_EVENT_ACHIEVEMENT_PROGRESS_INDICATOR_UPDATE):
            progress = AchievementToast(kind: .progress, title: event.title, detail: event.measured, badge: event.badge)
        case UInt32(RC_CLIENT_EVENT_ACHIEVEMENT_PROGRESS_INDICATOR_HIDE):
            progress = nil
        case UInt32(RC_CLIENT_EVENT_LEADERBOARD_STARTED):
            show(AchievementToast(kind: .info, title: "Leaderboard attempt started".localized, detail: event.title))
        case UInt32(RC_CLIENT_EVENT_LEADERBOARD_FAILED):
            show(AchievementToast(kind: .info, title: "Leaderboard attempt failed".localized, detail: event.title))
        case UInt32(RC_CLIENT_EVENT_LEADERBOARD_SUBMITTED):
            show(AchievementToast(kind: .info, title: "Leaderboard score submitted".localized,
                                  detail: [event.title, event.measured].compactMap { $0 }.joined(separator: " · ")))
        case UInt32(RC_CLIENT_EVENT_RESET):
            // Turning hardcore on mid-game restarts it, as RetroAchievements requires.
            session?.restart()
        case UInt32(RC_CLIENT_EVENT_SERVER_ERROR):
            show(AchievementToast(kind: .info, title: "RetroAchievements".localized, detail: event.detail))
        case UInt32(RC_CLIENT_EVENT_DISCONNECTED):
            show(AchievementToast(kind: .info, title: "RetroAchievements".localized,
                                  detail: "Offline. Unlocks will be sent when the connection returns.".localized))
        case UInt32(RC_CLIENT_EVENT_RECONNECTED):
            show(AchievementToast(kind: .info, title: "RetroAchievements".localized, detail: "Back online. Unlocks sent.".localized))
        default: break
        }
    }

    #if DEBUG
    /// Test hook: `-testAchievementToast` shows an unlock notice a few seconds into a game, for checking its look.
    func showTestToast() {
        show(AchievementToast(kind: .unlocked, title: "Trailblazer", detail: "Finish the first world without losing a life.",
                              points: 10))
    }
    #endif

    private func show(_ toast: AchievementToast) {
        toasts.append(toast)
        guard toastTask == nil else { return }
        toastTask = Task { [weak self] in
            while let self, !self.toasts.isEmpty {
                try? await Task.sleep(for: .seconds(self.toasts[0].kind == .unlocked || self.toasts[0].kind == .mastered ? 5 : 3.5))
                guard !Task.isCancelled else { break }
                if !self.toasts.isEmpty { self.toasts.removeFirst() }
            }
            self?.toastTask = nil
        }
    }

    // MARK: Game page

    /// Fetches the game's achievements and the player's unlocks, unless they are already here.
    func refreshList(for game: Game, file: URL, force: Bool = false) {
        guard let login = RetroAchievementsCredentials.read(), game.system.supportsRetroAchievements else { return }
        if !force, gameLists[game.id] != nil { return }
        Task {
            guard let hash = await Self.hash(of: game, file: file) else {
                gameListErrors[game.id] = "This game file isn't one RetroAchievements recognizes."
                return
            }
            do {
                let list = try await Self.fetchList(hash: hash, login: login)
                if let list {
                    gameLists[game.id] = list
                    gameListErrors[game.id] = nil
                } else {
                    gameListErrors[game.id] = "This game file isn't one RetroAchievements recognizes."
                }
            } catch {
                if gameLists[game.id] == nil { gameListErrors[game.id] = "Couldn't reach RetroAchievements. Check the connection and try again." }
            }
        }
    }

    private func markUnlocked(_ id: UInt32, in game: Game) {
        guard var list = gameLists[game.id], let index = list.achievements.firstIndex(where: { $0.id == id }) else { return }
        list.achievements[index].unlocked = true
        gameLists[game.id] = list
    }

    // MARK: Hashing

    private static var hashes: [String: String] = [:]

    /// RetroAchievements' hash of the game's file, worked out once per file version (a large disc takes a moment).
    nonisolated static func hash(of game: Game, file: URL) async -> String? {
        guard let console = game.system.retroAchievementsConsole else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let stamp = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(game.id.uuidString)-\(attributes?[.size] as? Int ?? 0)-\(Int(stamp))"
        if let known = await MainActor.run(body: { hashes[key] }) { return known }
        let computed = await Task.detached(priority: .utility) { hashFile(file, console: console) }.value
        if let computed { await MainActor.run { hashes[key] = computed } }
        return computed
    }

    /// libchdr for .chd discs comes from the PlayStation core.
    private nonisolated static let prepareDiscReader: Void = {
        let name = LibretroCore.Kind.pcsx.rawValue
        let path = (Bundle.main.privateFrameworksPath ?? "") + "/\(name).framework/\(name)"
        path.withCString { texel_cheevos_set_chd_library($0) }
    }()

    /// RetroAchievements' hash of one file for a console, or nil when it can't be worked out.
    nonisolated static func hashFile(_ file: URL, console: UInt32) -> String? {
        _ = prepareDiscReader
        var hash = [CChar](repeating: 0, count: 33)
        guard texel_cheevos_hash_file(&hash, console, file.path) != 0 else { return nil }
        return String(cString: hash)
    }

    // MARK: Requests for the game page (rc_api, outside rc_client)

    private nonisolated static func fetchList(hash: String, login: RetroAchievementsCredentials.Login) async throws -> GameAchievements? {
        var request = rc_api_request_t()
        let made = login.username.withCString { user in
            login.token.withCString { token in
                hash.withCString { hash in
                    var parameters = rc_api_fetch_game_sets_request_t(username: user, api_token: token, game_id: 0, game_hash: hash)
                    return rc_api_init_fetch_game_sets_request(&request, &parameters)
                }
            }
        }
        guard made == Int32(RC_OK) else { return nil }
        let body = try await send(&request)
        var sets = rc_api_fetch_game_sets_response_t()
        defer { rc_api_destroy_fetch_game_sets_response(&sets) }
        let parsed = body.withServerResponse { rc_api_process_fetch_game_sets_server_response(&sets, $0) }
        guard parsed == Int32(RC_OK), sets.response.succeeded != 0, sets.id != 0 else {
            if parsed == Int32(RC_OK), sets.response.succeeded != 0 { return nil }
            throw RetroAchievementsError("Couldn't reach RetroAchievements.")
        }
        var entries: [AchievementEntry] = []
        for setIndex in 0..<Int(sets.num_sets) {
            let set = sets.sets[setIndex]
            for index in 0..<Int(set.num_achievements) {
                let achievement = set.achievements[index]
                guard achievement.category == UInt32(RC_ACHIEVEMENT_CATEGORY_CORE) else { continue }
                entries.append(AchievementEntry(
                    id: achievement.id, title: achievement.title.map { String(cString: $0) } ?? "",
                    description: achievement.description.map { String(cString: $0) } ?? "",
                    points: Int(achievement.points),
                    badge: achievement.badge_url.flatMap { URL(string: String(cString: $0)) },
                    lockedBadge: achievement.badge_locked_url.flatMap { URL(string: String(cString: $0)) },
                    unlocked: false))
            }
        }
        let title = sets.title.map { String(cString: $0) } ?? ""
        let gameID = sets.id
        let unlocked = (try? await unlocks(gameID: gameID, login: login)) ?? []
        for index in entries.indices where unlocked.contains(entries[index].id) { entries[index].unlocked = true }
        return GameAchievements(gameID: gameID, title: title, achievements: entries)
    }

    private nonisolated static func unlocks(gameID: UInt32, login: RetroAchievementsCredentials.Login) async throws -> Set<UInt32> {
        var request = rc_api_request_t()
        let made = login.username.withCString { user in
            login.token.withCString { token in
                // Softcore unlocks include the hardcore ones.
                var parameters = rc_api_fetch_user_unlocks_request_t(username: user, api_token: token, game_id: gameID, hardcore: 0)
                return rc_api_init_fetch_user_unlocks_request(&request, &parameters)
            }
        }
        guard made == Int32(RC_OK) else { return [] }
        let body = try await send(&request)
        var response = rc_api_fetch_user_unlocks_response_t()
        defer { rc_api_destroy_fetch_user_unlocks_response(&response) }
        guard body.withServerResponse({ rc_api_process_fetch_user_unlocks_server_response(&response, $0) }) == Int32(RC_OK),
              response.response.succeeded != 0 else { return [] }
        return Set((0..<Int(response.num_achievement_ids)).map { response.achievement_ids[$0] })
    }

    /// Sends an rc_api request (and frees it).
    private nonisolated static func send(_ request: inout rc_api_request_t) async throws -> ServerReply {
        let http = urlRequest(url: request.url, post: request.post_data, contentType: request.content_type, core: "")
        rc_api_destroy_request(&request)
        guard let http else { throw RetroAchievementsError("Couldn't reach RetroAchievements.") }
        let (data, response) = try await URLSession.shared.data(for: http)
        return ServerReply(body: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    nonisolated fileprivate static func urlRequest(url: UnsafePointer<CChar>?, post: UnsafePointer<CChar>?,
                                                  contentType: UnsafePointer<CChar>?, core: String) -> URLRequest? {
        guard let url, let address = URL(string: String(cString: url)) else { return nil }
        var request = URLRequest(url: address, timeoutInterval: 30)
        request.setValue(userAgent(core: core), forHTTPHeaderField: "User-Agent")
        if let post {
            request.httpMethod = "POST"
            request.httpBody = Data(String(cString: post).utf8)
            request.setValue(contentType.map { String(cString: $0) } ?? "application/x-www-form-urlencoded",
                             forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// The core part of the user agent while a game plays, read by the server call off the main thread.
    nonisolated(unsafe) fileprivate static var activeCoreClause = ""
}

// MARK: - C callbacks

private final class ContinuationBox {
    let continuation: CheckedContinuation<Int32, Never>
    init(_ continuation: CheckedContinuation<Int32, Never>) { self.continuation = continuation }
}

private final class LoadBox {
    let generation: Int
    init(generation: Int) { self.generation = generation }
}

struct ServerReply {
    let body: Data
    let status: Int

    func withServerResponse<T>(_ work: (UnsafePointer<rc_api_server_response_t>) -> T) -> T {
        var bytes = body
        bytes.append(0)
        return bytes.withUnsafeBytes { raw in
            var response = rc_api_server_response_t(body: raw.baseAddress?.assumingMemoryBound(to: CChar.self),
                                                    body_length: body.count, http_status_code: Int32(status))
            return work(&response)
        }
    }
}

/// The parts of an rc_client event the interface needs, copied before rc_client reuses its memory.
private struct CopiedEvent: Sendable {
    let type: UInt32
    let id: UInt32
    let title: String
    let detail: String?
    let measured: String?
    let badge: URL?
    let points: Int

    init(_ event: rc_client_event_t) {
        type = event.type
        if let achievement = event.achievement?.pointee {
            id = achievement.id
            title = achievement.title.map { String(cString: $0) } ?? ""
            detail = achievement.description.map { String(cString: $0) }
            var progress = achievement.measured_progress
            measured = withUnsafeBytes(of: &progress) { raw in
                let text = String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
                return text.isEmpty ? nil : text
            }
            badge = achievement.badge_url.flatMap { URL(string: String(cString: $0)) }
            points = Int(achievement.points)
        } else if let leaderboard = event.leaderboard?.pointee {
            id = leaderboard.id
            title = leaderboard.title.map { String(cString: $0) } ?? ""
            detail = leaderboard.description.map { String(cString: $0) }
            measured = leaderboard.tracker_value.map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
            badge = nil
            points = 0
        } else {
            id = 0
            title = ""
            detail = event.server_error?.pointee.error_message.map { String(cString: $0) }
            measured = nil
            badge = nil
            points = 0
        }
    }
}

private let eventHandler: rc_client_event_handler_t = { event, _ in
    guard let event else { return }
    let copied = CopiedEvent(event.pointee)
    DispatchQueue.main.async { RetroAchievements.shared.handle(copied) }
}

private final class ServerCallback: @unchecked Sendable {
    let callback: rc_client_server_callback_t
    let data: UnsafeMutableRawPointer?
    init(_ callback: rc_client_server_callback_t, _ data: UnsafeMutableRawPointer?) {
        self.callback = callback
        self.data = data
    }

    func finish(_ reply: ServerReply) {
        reply.withServerResponse { callback($0, data) }
    }
}

/// rc_client's HTTP requests, sent with URLSession. The request is copied before this returns.
private let serverCall: rc_client_server_call_t = { request, callback, callbackData, _ in
    guard let callback else { return }
    let reply = ServerCallback(callback, callbackData)
    guard let request = request?.pointee,
          let http = RetroAchievements.urlRequest(url: request.url, post: request.post_data, contentType: request.content_type,
                                                  core: RetroAchievements.activeCoreClause) else {
        reply.finish(ServerReply(body: Data(), status: Int(RC_API_SERVER_RESPONSE_CLIENT_ERROR)))
        return
    }
    URLSession.shared.dataTask(with: http) { data, response, error in
        if error != nil || data == nil {
            // rc_client retries these (unlocks are kept until the connection returns).
            reply.finish(ServerReply(body: Data(), status: Int(RC_API_SERVER_RESPONSE_RETRYABLE_CLIENT_ERROR)))
        } else {
            reply.finish(ServerReply(body: data ?? Data(), status: (response as? HTTPURLResponse)?.statusCode ?? 0))
        }
    }.resume()
}
