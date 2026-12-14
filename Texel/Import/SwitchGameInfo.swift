import Foundation

/// A Switch game's own title, publisher, version and icon, as the console shows them (its NACP and icon, read by the
/// engine's `texel_switch_game_info`, MeloNX patch 0026). Texel uses the icon as the game's cover and the title to
/// find its wide, portrait and banner art, since file names ("TMNT Shredders Revenge") rarely match a catalog.
struct SwitchGameInfo: Equatable {
    let title: String
    let developer: String
    /// "0100fe701475a000"; zeros for homebrew without one.
    let titleID: String
    let version: String
    let icon: Data?

    private struct File: Decodable {
        let titleName: String
        let titleId: String?
        let developer: String?
        let version: String?
    }

    /// What the engine wrote into `folder`: info.json and, when the game has one, icon.jpg.
    init?(folder: URL) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("info.json")),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        let title = file.titleName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        self.title = title
        developer = file.developer ?? ""
        titleID = file.titleId ?? ""
        version = file.version ?? ""
        let iconURL = folder.appendingPathComponent("icon.jpg")
        let size = (try? iconURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        icon = size > 0 && size <= 8 << 20 ? try? Data(contentsOf: iconURL) : nil
    }

    init(title: String, developer: String = "", titleID: String = "", version: String = "", icon: Data? = nil) {
        self.title = title
        self.developer = developer
        self.titleID = titleID
        self.version = version
        self.icon = icon
    }

    /// The square icon as the game's box art, as for a Vita game's LiveArea icon (`VitaContent.packageArt`).
    var packageArt: [ArtKind: Data] {
        guard let icon, let jpeg = CoverFiles.normalized(icon) else { return [:] }
        return [.box: jpeg]
    }
}

/// How one read went.
enum SwitchGameInfoStatus: Equatable {
    case read
    /// The file can't be read: damaged, not a game, or keys that don't open it.
    case unreadable
    /// A game is running or starting. Nothing was touched; try again later.
    case busy
    /// No engine, an engine without the call, or (for .nsp and .xci) no Switch keys imported yet.
    case unavailable
}

/// Reads one game into a folder. Blocking: called off the main thread, one game at a time.
protocol SwitchGameInfoReading: Sendable {
    func readGameInfo(of game: URL, into folder: URL) -> SwitchGameInfoStatus
}

/// The bundled engine. Never touches a running game: the engine refuses while one runs (-1), and Texel doesn't even
/// ask while a Switch session is open.
struct SwitchEngineGameInfo: SwitchGameInfoReading {
    func readGameInfo(of game: URL, into folder: URL) -> SwitchGameInfoStatus {
        // Homebrew (.nro) carries a plain icon and NACP; packaged games need the player's keys.
        let needsKeys = game.pathExtension.lowercased() != "nro"
        guard SwitchCore.isInstalled,
              !needsKeys || FileManager.default.fileExists(atPath: SwitchCore.keysURL.path) else { return .unavailable }
        guard !SwitchSession.isOpen else { return .busy }
        guard let core = try? SwitchCore.shared.get(), let read = core.gameInfo else { return .unavailable }
        let vulkan = (Bundle.main.privateFrameworksPath ?? "") + "/MoltenVK.framework/MoltenVK"
        let result = read(game.path, SwitchCore.dataDirectory.path, vulkan, folder.path)
        switch result {
        case 1: return .read
        case -1: return .busy
        default: return .unreadable
        }
    }
}

/// Keeps each Switch game's information in Application Support/SwitchGameInfo/<game id>/, read once by the engine.
final class SwitchGameInfoLoader: @unchecked Sendable {
    enum Outcome: Equatable {
        case info(SwitchGameInfo)
        /// A game is running: nothing read, nothing remembered.
        case busy
        case none
    }

    let directory: URL
    private let reader: SwitchGameInfoReading
    private let keysURL: URL
    /// The Switch data folder, where `SwitchPackage` installs each game's update.
    private let switchData: URL
    private let queue = DispatchQueue(label: "app.texel.switch-game-info", qos: .utility)
    private let lock = NSLock()
    /// Games the engine couldn't read, with the keys file's date then: new keys are worth another try.
    private var unreadable: [UUID: Date?] = [:]
    /// Bumped by `invalidate`: a read that started before it isn't kept.
    private var generation = 0
    private var observer: NSObjectProtocol?

    init(directory: URL, reader: SwitchGameInfoReading, keysURL: URL = SwitchCore.keysURL,
         switchData: URL = SwitchCore.dataDirectory) {
        self.directory = directory
        self.reader = reader
        self.keysURL = keysURL
        self.switchData = switchData
        // The version (and title and icon) change with the update: read the game again after one is added or removed.
        observer = NotificationCenter.default.addObserver(forName: SwitchPackage.updateDidChange, object: nil, queue: nil) { [weak self] note in
            guard let self, let base = note.userInfo?["base"] as? UInt64,
                  (note.userInfo?["data"] as? URL)?.standardizedFileURL == self.switchData.standardizedFileURL else { return }
            self.invalidate(forGame: base)
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func folder(for id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// What was read for the game, unless its update was installed after that (then it is forgotten, and `load`
    /// reads it again).
    func cached(for id: UUID) -> SwitchGameInfo? {
        let folder = folder(for: id)
        guard let info = SwitchGameInfo(folder: folder) else { return nil }
        if predatesUpdate(folder) {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        return info
    }

    /// The base title ID in a cached info.json, without reading the icon.
    private static func baseTitleID(in folder: URL) -> UInt64? {
        struct File: Decodable { let titleId: String? }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("info.json")),
              let text = try? JSONDecoder().decode(File.self, from: data).titleId,
              let id = UInt64(text, radix: 16), id != 0 else { return nil }
        return id & ~0x1FFF
    }

    /// True when the game's update was installed after its information was read (so the version is the old one).
    private func predatesUpdate(_ folder: URL) -> Bool {
        guard let base = Self.baseTitleID(in: folder) else { return false }
        func date(_ url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
        guard let installed = date(SwitchPackage.metadataURL(forGame: base, in: switchData)),
              let read = date(folder.appendingPathComponent("info.json")) else { return false }
        return installed > read
    }

    /// Forgets what was read for the game `base` (found by the title ID in each cached info.json), after its update was
    /// installed, replaced or removed. Also forgets which games were unreadable: an update can make a game readable.
    func invalidate(forGame base: UInt64) {
        lock.withLock {
            generation += 1
            unreadable.removeAll()
        }
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil && Self.baseTitleID(in: folder) == base {
            try? fm.removeItem(at: folder)
        }
    }

    func remove(for id: UUID) {
        try? FileManager.default.removeItem(at: folder(for: id))
    }

    private var keysStamp: Date? {
        (try? keysURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// The game's information, from the cache or read now (off the main thread, one game at a time).
    func load(_ file: URL, id: UUID) async -> Outcome {
        if let info = cached(for: id) { return .info(info) }
        if lock.withLock({ unreadable[id].map { $0 == keysStamp } ?? false }) { return .none }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: read(file, id: id)) }
        }
    }

    private func read(_ file: URL, id: UUID, retry: Bool = true) -> Outcome {
        // Another caller may have read it while this one waited.
        if let info = cached(for: id) { return .info(info) }
        let started = lock.withLock { generation }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".\(id.uuidString)-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let stamp = keysStamp
        switch reader.readGameInfo(of: file, into: staging) {
        case .read:
            guard let info = SwitchGameInfo(folder: staging) else { break }
            // An update was added or removed while the engine read: read again, once, so the version is current.
            if lock.withLock({ generation != started }) {
                if retry { return read(file, id: id, retry: false) }
                return .info(info)
            }
            let target = folder(for: id)
            try? fm.removeItem(at: target)
            try? fm.moveItem(at: staging, to: target)
            return .info(info)
        case .busy:
            return .busy
        case .unavailable:
            return .none
        case .unreadable:
            break
        }
        lock.withLock { unreadable[id] = stamp }
        return .none
    }
}
