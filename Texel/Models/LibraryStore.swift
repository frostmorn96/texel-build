import Foundation
import Observation

/// The game library: a JSON index in Application Support plus one folder per game in Documents/Games.
@Observable
final class LibraryStore {
    private(set) var games: [Game] = []

    @ObservationIgnored private let fm = FileManager.default
    @ObservationIgnored private let documents: URL
    @ObservationIgnored private let support: URL
    @ObservationIgnored private var requestedGridArt: Set<Game.ID> = []
    @ObservationIgnored private var pendingGridArt: [Game.ID] = []
    /// Index entries this version can't read (a console added by a newer Texel, or a damaged entry). They are
    /// written back unchanged, so opening the library in an older version never drops games.
    @ObservationIgnored private var unreadableEntries: [Any] = []
    /// True when library.json isn't a list at all and no copy of it could be kept. The index is then never overwritten.
    @ObservationIgnored private var indexUnreadable = false
    /// Each Switch game's own title and icon (`SwitchGameInfo`), read by the engine once and kept on disk.
    @ObservationIgnored let switchInfo: SwitchGameInfoLoader
    @ObservationIgnored private var requestedSwitchArt: Set<Game.ID> = []
    @ObservationIgnored private var pendingSwitchArt: [Game.ID] = []

    var gamesDirectory: URL {
        let url = documents.appendingPathComponent("Games", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var indexURL: URL {
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("library.json")
    }

    init(documents: URL = LibraryStore.defaultDocuments, support: URL = LibraryStore.defaultSupport,
         switchInfoReader: SwitchGameInfoReading = SwitchEngineGameInfo()) {
        self.documents = documents
        self.support = support
        switchInfo = SwitchGameInfoLoader(directory: support.appendingPathComponent("SwitchGameInfo", isDirectory: true),
                                          reader: switchInfoReader)
        load()
        nameFoldersReadably()
        #if DEBUG
        if ScreenshotMode.isOn { ScreenshotMode.seed(self) }
        #endif
        if ProcessInfo.processInfo.arguments.contains("-seedDemoLibrary"), games.isEmpty {
            seedDemo()
        }
    }

    /// The player's library, or in screenshot mode (debug builds) a separate one that leaves theirs alone.
    static var defaultDocuments: URL {
        #if DEBUG
        if ScreenshotMode.isOn { return ScreenshotMode.documents }
        #endif
        return .documentsDirectory
    }

    static var defaultSupport: URL {
        #if DEBUG
        if ScreenshotMode.isOn { return ScreenshotMode.support }
        #endif
        return .applicationSupportDirectory
    }

    // MARK: Queries

    var systemsInLibrary: [GameSystem] {
        let present = Set(games.map(\.system))
        return GameSystem.allCases.filter(present.contains)
    }

    /// Play history leads the shelf. Unplayed favorites and recent imports fill any open places.
    func quickPlayGames(in system: GameSystem? = nil) -> [Game] {
        let ranked = games.filter { system == nil || $0.system == system }.sorted { left, right in
            if left.lastPlayedAt != right.lastPlayedAt {
                return (left.lastPlayedAt ?? .distantPast) > (right.lastPlayedAt ?? .distantPast)
            }
            if left.lastPlayedAt == nil, left.isFavorite != right.isFavorite { return left.isFavorite }
            if left.addedAt != right.addedAt { return left.addedAt > right.addedAt }
            return left.displayTitle.localizedStandardCompare(right.displayTitle) == .orderedAscending
        }
        return Array(ranked.prefix(6))
    }

    func games(in system: GameSystem?, matching query: String = "") -> [Game] {
        games
            .filter { system == nil || $0.system == system }
            .filter { $0.matches(search: query) }
            .sorted { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }
    }

    /// The whole library for the controller layout's All tab: the games that were played first, the most recent
    /// first, then the rest by title. That layout has no "Jump back in" row, so this is where recent games are found.
    func gamesRecentFirst() -> [Game] { Self.recentFirst(games) }

    static func recentFirst(_ games: [Game]) -> [Game] {
        games.sorted { left, right in
            switch (left.lastPlayedAt, right.lastPlayedAt) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return left.displayTitle.localizedCaseInsensitiveCompare(right.displayTitle) == .orderedAscending
            }
        }
    }

    func fileURL(for game: Game) -> URL {
        gamesDirectory.appendingPathComponent(game.folder, isDirectory: true).appendingPathComponent(game.fileName)
    }

    // MARK: Mutations

    func add(_ new: [Game]) {
        games.append(contentsOf: new)
        save()
        NotificationCenter.default.post(name: .texelLibraryContentsChanged, object: self)
    }

    /// Publish the library entry only after the complete ROM folder has arrived.
    @MainActor
    func installSyncedGame(_ entry: SyncedGame, from staging: URL, reusing previousID: UUID?) throws -> Game {
        guard let system = GameSystem(rawValue: entry.system) else { throw SyncProblem("Update Texel to open this console's games.") }
        let primary = staging.appendingPathComponent(entry.launch)
        if DiscFiles.isDescriptor(primary) { _ = try DiscFiles.companions(of: primary) }
        let size = entry.files.values.reduce(Int64(0)) { $0 + $1.size }
        var game = Game(title: entry.title, system: system, folder: UUID().uuidString, fileName: entry.launch, sizeBytes: size)
        game.syncCopyID = entry.copyID
        if let previousID, !games.contains(where: { $0.id == previousID }) { game.id = previousID }
        let destination = gamesDirectory.appendingPathComponent(game.folder, isDirectory: true)
        try fm.moveItem(at: staging, to: destination)
        do {
            try writeIndex(games + [game])
            games.append(game)
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
        return game
    }

    @MainActor
    func markSyncCopy(_ copyID: UUID, for id: UUID) throws {
        guard let index = games.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        var updated = games
        updated[index].syncCopyID = copyID
        try writeIndex(updated)
        games = updated
    }

    func delete(_ game: Game) {
        CoverFiles.removeAll(for: game.id)
        switchInfo.remove(for: game.id)
        if !game.isDemo {
            try? fm.removeItem(at: gamesDirectory.appendingPathComponent(game.folder, isDirectory: true))
        }
        games.removeAll { $0.id == game.id }
        save()
        NotificationCenter.default.post(name: .texelLibraryContentsChanged, object: self)
    }

    /// Gives the game a name of the player's own (`Game.customTitle`). A blank name, or the original title, resets it.
    /// Only the name on screen changes: the title, folder, saves and artwork stay as they are.
    func rename(_ game: Game, to name: String) {
        update(game) { $0.customTitle = Game.customTitle(from: name, original: $0.title) }
    }

    /// Back to the title the game was imported with.
    func resetName(_ game: Game) {
        update(game) { $0.customTitle = nil }
    }

    func toggleFavorite(_ game: Game) {
        update(game) { $0.isFavorite.toggle() }
    }

    /// Points a game at another file in its folder, e.g. the decrypted .cxi a .cia became (`N3DSDecryption`).
    func replaceLaunchFile(of game: Game, with fileName: String) {
        update(game) { entry in
            entry.fileName = fileName
            let url = gamesDirectory.appendingPathComponent(entry.folder, isDirectory: true).appendingPathComponent(fileName)
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize { entry.sizeBytes = Int64(size) }
        }
        NotificationCenter.default.post(name: .texelLibraryContentsChanged, object: self)
    }

    func markPlayed(_ game: Game) {
        update(game) { $0.lastPlayedAt = Date() }
    }

    /// Stores JPEG data as one kind of artwork for a game.
    @discardableResult
    func setArt(_ data: Data, kind: ArtKind, for id: Game.ID) -> Bool {
        guard let index = games.firstIndex(where: { $0.id == id }) else { return false }
        do {
            try data.write(to: CoverFiles.url(for: id, kind: kind), options: .atomic)
            games[index].coverUpdatedAt = Date()
            save()
            return true
        } catch { return false }
    }

    func removeArt(for game: Game) {
        CoverFiles.removeAll(for: game.id)
        update(game) { $0.coverUpdatedAt = nil }
    }

    /// Fetches every kind of artwork for one game. Returns how many kinds were found.
    @discardableResult
    func fetchArt(for game: Game) async -> Int {
        let native = await switchGameInfo(for: game)?.title
        let art = await CoverArt.shared.fetchAll(
            originalName: game.originalName ?? game.title, title: game.title, system: game.system, nativeTitle: native)
        for (kind, data) in art { setArt(data, kind: kind, for: game.id) }
        let own = packageArt(for: game).filter { art[$0.key] == nil && !CoverFiles.has($0.key, for: game.id)
            && !iconWouldHidePortrait($0.key, game: game, fetched: art) }
        for (kind, data) in own { setArt(data, kind: kind, for: game.id) }
        return art.count + own.count
    }

    /// Artwork inside the game's own files, used for the kinds no catalog has: a Vita game's icon and LiveArea
    /// background, and a Switch game's icon (once `switchGameInfo` has read it). Box scans for most Vita games
    /// aren't in any database, and none for the Switch are.
    /// A Switch game's square icon fills the box slot only when there is no portrait art. The console grid shows the
    /// box first, so the icon would otherwise hide SteamGridDB's tall cover behind a letterboxed square.
    func iconWouldHidePortrait(_ kind: ArtKind, game: Game, fetched: [ArtKind: Data]) -> Bool {
        game.system == .nintendoSwitch && kind == .box && (fetched[.portrait] != nil || CoverFiles.has(.portrait, for: game.id))
    }

    func packageArt(for game: Game) -> [ArtKind: Data] {
        guard !game.isDemo, !ScreenshotMode.isOn else { return [:] }
        switch game.system {
        case .vita: return VitaContent.packageArt(for: fileURL(for: game))
        case .nintendoSwitch: return switchInfo.cached(for: game.id)?.packageArt ?? [:]
        default: return [:]
        }
    }

    /// A Switch game's own title and icon, read by the engine the first time (off the main thread, one game at a
    /// time, never while a Switch game runs). Nil for other consoles, while a game runs, and quietly when there are no
    /// Switch keys or the file can't be read.
    func switchGameInfo(for game: Game) async -> SwitchGameInfo? {
        guard case .info(let info) = await switchGameInfoOutcome(for: game) else { return nil }
        return info
    }

    /// A Switch game's information if it was already read (and is still current), without asking the engine.
    func cachedSwitchGameInfo(for game: Game) -> SwitchGameInfo? {
        guard game.system == .nintendoSwitch, !game.isDemo, !ScreenshotMode.isOn else { return nil }
        return switchInfo.cached(for: game.id)
    }

    private func switchGameInfoOutcome(for game: Game) async -> SwitchGameInfoLoader.Outcome {
        guard game.system == .nintendoSwitch, !game.isDemo, !ScreenshotMode.isOn else { return .none }
        return await switchInfo.load(fileURL(for: game), id: game.id)
    }

    /// The title to look a game up by in the artwork catalogs: a Switch game's own title once known, else its name.
    func catalogTitle(for game: Game) -> String {
        guard game.system == .nintendoSwitch, let info = switchInfo.cached(for: game.id) else { return game.title }
        return info.title
    }

    /// Fetches artwork again for every game. Returns how many games got at least one image.
    func refreshAllArt() async -> Int {
        var found = 0
        for game in games where !game.isDemo {
            if await fetchArt(for: game) > 0 { found += 1 }
        }
        return found
    }

    /// Visible mixed-library tiles share one serial queue. A missing catalog match is tried once per session.
    @MainActor
    func prepareGridArt(for game: Game, preferring kind: ArtKind) {
        // A Switch game without art gets its own icon first (and then catalog art by its own title).
        if game.system == .nintendoSwitch, !CoverFiles.has(.box, for: game.id) { prepareSwitchArt(for: [game]) }
        guard kind == .wide || kind == .portrait, !game.isDemo, game.coverUpdatedAt != nil,
              !requestedGridArt.contains(game.id), !CoverFiles.has(kind, for: game.id),
              SteamGridDB.key != nil else { return }
        requestedGridArt.insert(game.id)
        pendingGridArt.append(game.id)
        guard pendingGridArt.count == 1 else { return }
        Task {
            while let id = pendingGridArt.first {
                if let current = games.first(where: { $0.id == id }), current.coverUpdatedAt != nil {
                    _ = await fetchMissingArt(for: current, kinds: [.wide, .portrait])
                }
                pendingGridArt.removeFirst()
            }
        }
    }

    /// Switch games in the library without a box picture: their icon and catalog art, fetched in the background one
    /// game at a time. Each game is tried once per session (again after a game was running at the time). With no
    /// argument, every such game in the library.
    @MainActor
    func prepareSwitchArt(for candidates: [Game]? = nil) {
        let wanted = (candidates ?? games).filter {
            $0.system == .nintendoSwitch && !$0.isDemo && !requestedSwitchArt.contains($0.id) && !CoverFiles.has(.box, for: $0.id)
        }
        guard !wanted.isEmpty, !ScreenshotMode.isOn else { return }
        requestedSwitchArt.formUnion(wanted.map(\.id))
        pendingSwitchArt.append(contentsOf: wanted.map(\.id))
        guard pendingSwitchArt.count == wanted.count else { return }
        Task {
            while let id = pendingSwitchArt.first {
                if let current = games.first(where: { $0.id == id }) {
                    if case .busy = await switchGameInfoOutcome(for: current) {
                        // A game is running: stop here, and let a later pass try these again.
                        pendingSwitchArt.forEach { requestedSwitchArt.remove($0) }
                        pendingSwitchArt.removeAll()
                        return
                    }
                    _ = await fetchMissingArt(for: current)
                }
                pendingSwitchArt.removeFirst()
            }
        }
    }

    @MainActor
    @discardableResult
    func fetchMissingArt(for entry: Game, kinds: Set<ArtKind> = Set(ArtKind.allCases)) async -> Int {
        guard let game = games.first(where: { $0.id == entry.id }) else { return 0 }
        let missing = kinds.filter { !CoverFiles.has($0, for: game.id) }
        guard !missing.isEmpty else { return 0 }
        let native = await switchGameInfo(for: game)?.title
        let art = await CoverArt.shared.fetchAll(originalName: game.originalName ?? game.title, title: game.title,
                                                system: game.system, nativeTitle: native, kinds: missing)
        // A picker edit, removal or reclassification can happen while the requests are in flight.
        guard let current = games.first(where: { $0.id == game.id }),
              current.title == game.title, current.system == game.system,
              game.coverUpdatedAt == nil || current.coverUpdatedAt != nil else { return 0 }
        var additions = art.filter { !CoverFiles.has($0.key, for: game.id) }
        for (kind, data) in packageArt(for: game) where missing.contains(kind) && additions[kind] == nil
            && !CoverFiles.has(kind, for: game.id) && !iconWouldHidePortrait(kind, game: game, fetched: additions) {
            additions[kind] = data
        }
        for (kind, data) in additions { setArt(data, kind: kind, for: game.id) }
        return additions.count
    }

    /// Fetches artwork for games that are missing a kind. Returns how many games gained something.
    @MainActor
    func findMissingArt() async -> Int {
        var found = 0
        for game in games where !game.isDemo {
            if await fetchMissingArt(for: game) > 0 { found += 1 }
        }
        return found
    }

    func setSystem(_ system: GameSystem, for game: Game) {
        update(game) { $0.system = system }
    }

    private func update(_ game: Game, _ change: (inout Game) -> Void) {
        guard let index = games.firstIndex(where: { $0.id == game.id }) else { return }
        change(&games[index])
        save()
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let read = Self.readIndex(data)
        games = read.games
        unreadableEntries = read.unreadable
        if read.damaged {
            // Keep a copy of the file as it was before the library starts over. Without that copy, never overwrite it.
            let copy = support.appendingPathComponent("library-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            indexUnreadable = (try? fm.copyItem(at: indexURL, to: copy)) == nil
        }
    }

    /// Reads the index one entry at a time: an entry that doesn't decode is kept as it is instead of emptying the
    /// whole library. `damaged` is true only when the file isn't a JSON list.
    static func readIndex(_ data: Data) -> (games: [Game], unreadable: [Any], damaged: Bool) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let all = try? decoder.decode([Game].self, from: data) { return (all, [], false) }
        guard let entries = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return ([], [], true) }
        var games: [Game] = [], unreadable: [Any] = []
        for entry in entries {
            if let entryData = try? JSONSerialization.data(withJSONObject: entry),
               let game = try? decoder.decode(Game.self, from: entryData) {
                games.append(game)
            } else {
                unreadable.append(entry)
            }
        }
        return (games, unreadable, false)
    }

    private func save() {
        try? writeIndex(games)
    }

    // MARK: Readable folder names

    private var folderRenamesURL: URL { support.appendingPathComponent("folder-renames.json") }

    /// Renames game folders named with a UUID (before 1.0.7) after their games (`GameFolderName`), so players can tell
    /// them apart in Files. Only the folder's name changes; its files, saves and settings stay as they are.
    ///
    /// The planned renames are written down first. If the app stops between moving the folders and writing the index,
    /// the next launch matches each game with whichever of its two folders exists (`finishFolderRenames`). A folder
    /// that can't be moved keeps its old name, and if the index can't be written every folder is moved back.
    func nameFoldersReadably() {
        guard !indexUnreadable, finishFolderRenames() else { return }
        let root = gamesDirectory
        var claimed = Set(games.map { $0.folder.lowercased() })
        var plan: [FolderRename] = []
        for game in games where !game.isDemo && GameFolderName.isOldStyle(game.folder) {
            let folder = root.appendingPathComponent(game.folder, isDirectory: true)
            guard fm.fileExists(atPath: folder.path) else { continue }
            let name = GameFolderName.available(
                title: game.title, system: game.system, file: folder.appendingPathComponent(game.fileName),
                uuid: game.folder) { candidate in
                    claimed.contains(candidate.lowercased()) || self.fm.fileExists(atPath: root.appendingPathComponent(candidate).path)
                }
            guard name != game.folder, SyncedGame.safePath(name) else { continue }
            claimed.insert(name.lowercased())
            plan.append(FolderRename(id: game.id, from: game.folder, to: name))
        }
        guard !plan.isEmpty, let journal = try? JSONEncoder().encode(plan),
              (try? journal.write(to: folderRenamesURL, options: .atomic)) != nil else { return }
        var moved: [FolderRename] = []
        for rename in plan {
            do {
                try fm.moveItem(at: root.appendingPathComponent(rename.from, isDirectory: true),
                                to: root.appendingPathComponent(rename.to, isDirectory: true))
                moved.append(rename)
            } catch {}
        }
        var updated = games
        for rename in moved {
            if let index = updated.firstIndex(where: { $0.id == rename.id }) { updated[index].folder = rename.to }
        }
        do {
            if !moved.isEmpty { try writeIndex(updated) }
            games = updated
        } catch {
            for rename in moved.reversed() {
                try? fm.moveItem(at: root.appendingPathComponent(rename.to, isDirectory: true),
                                 to: root.appendingPathComponent(rename.from, isDirectory: true))
            }
        }
        try? fm.removeItem(at: folderRenamesURL)
    }

    /// Puts right a rename that was interrupted: each game points at whichever of its old and new folders exists.
    /// False when that couldn't be written yet; the journal then stays for the next launch and nothing else is renamed.
    private func finishFolderRenames() -> Bool {
        guard let data = try? Data(contentsOf: folderRenamesURL),
              let plan = try? JSONDecoder().decode([FolderRename].self, from: data) else {
            try? fm.removeItem(at: folderRenamesURL)
            return true
        }
        let root = gamesDirectory
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(name).path) }
        var updated = games, changed = false
        for rename in plan {
            guard let index = updated.firstIndex(where: { $0.id == rename.id }) else { continue }
            let current = updated[index].folder
            if current == rename.from, !exists(rename.from), exists(rename.to) {
                updated[index].folder = rename.to
                changed = true
            } else if current == rename.to, !exists(rename.to), exists(rename.from) {
                updated[index].folder = rename.from
                changed = true
            }
        }
        if changed {
            // Without a written index, keep the journal so the next launch tries again.
            guard (try? writeIndex(updated)) != nil else { return false }
            games = updated
        }
        try? fm.removeItem(at: folderRenamesURL)
        return true
    }

    private func writeIndex(_ games: [Game]) throws {
        guard !indexUnreadable else { throw CocoaError(.fileReadCorruptFile) }
        try Self.encodeIndex(games, keeping: unreadableEntries).write(to: indexURL, options: .atomic)
    }

    static func encodeIndex(_ games: [Game], keeping unreadable: [Any]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(games)
        guard !unreadable.isEmpty, let known = try JSONSerialization.jsonObject(with: data) as? [Any] else { return data }
        return try JSONSerialization.data(withJSONObject: known + unreadable)
    }

    /// Placeholder entries with invented titles, for screenshots and layout work. No game files are created.
    private func seedDemo() {
        let demo: [(String, GameSystem, Int64, Int?)] = [
            ("Skyline Drifters", .ps2, 3_420_000_000, 1),
            ("Moss and Ember", .gamecube, 1_360_000_000, 2),
            ("Orbit Courier", .wii, 4_100_000_000, 5),
            ("Paper Kingdoms", .gba, 16_000_000, 9),
            ("Glacier Run", .n64, 32_000_000, nil),
            ("Tiny Foundry", .nds, 128_000_000, nil),
            ("Lanternfall", .ps1, 610_000_000, 20),
            ("Comet Rally", .psp, 890_000_000, nil),
            ("Hollow Reef", .snes, 4_000_000, nil),
            ("Clockwork Derby", .wiiu, 9_800_000_000, nil),
            ("Signal Peak", .genesis, 2_000_000, nil),
            ("Brass Lagoon", .ps2, 2_750_000_000, nil),
            ("Pocket Cartographer", .gbc, 2_000_000, nil),
            ("Thistle Knights", .nes, 512_000, nil),
        ]
        games = demo.map { title, system, size, daysAgo in
            var game = Game(title: title, system: system, folder: "demo", fileName: "demo", sizeBytes: size)
            game.isDemo = true
            if let daysAgo {
                game.lastPlayedAt = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date())
            }
            return game
        }
        games[0].isFavorite = true
        games[3].isFavorite = true
    }
}
