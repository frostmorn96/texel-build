import Foundation
import ZIPFoundation

/// What a `.texelbackup` holds, stored first in the archive as `manifest.json`.
struct BackupManifest: Codable {
    static let currentFormat = 1
    var format = currentFormat
    var created: Date
    var device: String
    var appVersion: String
    var includesGames: Bool
    /// The library when the backup was made, so saves follow their games to another device's library.
    var games: [Game]
    /// Paths relative to Application Support. Each one is restored whole: a file, or a folder that replaces the
    /// folder at the same place.
    var items: [String]
}

struct BackupRestoreResult: Equatable {
    var restored = 0
    /// Saves whose game is neither on this device nor in the backup.
    var skipped = 0
    /// Library entries for games the backup brought along. Their files are already in the Games folder.
    var newGames: [Game] = []
}

/// Backs up everything a player would lose with the app (free): battery saves, save states, every console save
/// folder in `ConsoleSave`'s rules, the Switch save system and, optionally, the games themselves. One zip archive
/// with the `.texelbackup` extension.
enum TexelBackup {
    static let fileExtension = "texelbackup"
    private static let manifestName = "manifest.json"
    private static let supportPrefix = "Support/"
    private static let gamesPrefix = "Games/"

    // MARK: What to back up

    /// The save locations that exist on this device, relative to Application Support.
    static func items(support: URL, games: [Game]) throws -> [String] {
        let fm = FileManager.default
        var paths: [String] = []
        func relative(_ url: URL) -> String? {
            let base = support.standardizedFileURL.path + "/"
            let path = url.standardizedFileURL.path
            return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
        }
        for (folder, directories) in [("Saves", false), ("States", true)] {
            let url = support.appendingPathComponent(folder, isDirectory: true)
            guard fm.fileExists(atPath: url.path) else { continue }
            for child in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
                let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true, (values.isDirectory == true) == directories else { continue }
                paths.append(folder + "/" + child.lastPathComponent)
            }
        }
        let rules = ConsoleSave.rules.filter { $0.kind == .direct } + games.flatMap { ConsoleSave.gameRules(for: $0.id) }
        for rule in rules {
            try rule.enumerate(in: support) { _, url in if let path = relative(url) { paths.append(path) } }
        }
        for folder in SwitchSaves.backupFolders where fm.fileExists(atPath: support.appendingPathComponent(folder).path) {
            paths.append(folder)
        }
        // A folder already covers anything inside it.
        let unique = Set(paths).sorted()
        return unique.filter { path in !unique.contains { path != $0 && path.hasPrefix($0 + "/") } }
    }

    /// Where a restore may write: the save locations `items` produces and nothing else (not the library index).
    static func allowed(_ path: String) -> Bool {
        guard SyncedGame.safePath(path) else { return false }
        let roots = ["Saves", "States", "GameSystems", "MemoryCards/Dreamcast"] + SwitchSaves.backupFolders
            + ConsoleSave.rules.filter { $0.kind == .direct }.map(\.root)
        return roots.contains { path.hasPrefix($0 + "/") || path == $0 && SwitchSaves.backupFolders.contains($0) }
    }

    // MARK: Creating

    /// Writes the archive. Call `SaveStateStore.finishWritesForSync()` first, and never while a game runs.
    static func create(at destination: URL, support: URL, gamesDirectory: URL, library: [Game], includeGames: Bool,
                       device: String, status: (String) -> Void = { _ in }) throws {
        let fm = FileManager.default
        let games = library.filter { !$0.isDemo }
        let items = try items(support: support, games: games)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let manifest = BackupManifest(created: Date(), device: device, appVersion: version, includesGames: includeGames,
                                      games: games, items: items)
        try? fm.removeItem(at: destination)
        let archive = try Archive(url: destination, accessMode: .create)
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(manifest)
            try archive.addEntry(with: manifestName, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
                data.subdata(in: Data.Index(position)..<Data.Index(position) + size)
            }
            status("Backing up saves")
            for item in items {
                try add(support.appendingPathComponent(item), as: supportPrefix + item, to: archive, compression: .deflate)
            }
            if includeGames {
                for game in games {
                    try Task.checkCancellation()
                    status(String(format: "Backing up %@".localized, game.displayTitle))
                    // Disc images and ROMs are often compressed already; storing them keeps a large backup fast.
                    try add(gamesDirectory.appendingPathComponent(game.folder, isDirectory: true), as: gamesPrefix + game.folder,
                            to: archive, compression: .none)
                }
            }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    private static func add(_ url: URL, as path: String, to archive: Archive, compression: CompressionMethod) throws {
        try Task.checkCancellation()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return }
        if values.isDirectory == true {
            try archive.addEntry(with: path + "/", type: .directory, uncompressedSize: Int64(0)) { _, _ in Data() }
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) {
                try add(child, as: path + "/" + child.lastPathComponent, to: archive, compression: compression)
            }
        } else if values.isRegularFile == true {
            try archive.addEntry(with: path, fileURL: url, compressionMethod: compression)
        }
    }

    // MARK: Restoring

    static func manifest(of url: URL) throws -> BackupManifest {
        let archive = try Archive(url: url, accessMode: .read)
        return try manifest(in: archive)
    }

    private static func manifest(in archive: Archive) throws -> BackupManifest {
        guard let entry = archive[manifestName] else { throw SyncProblem("This file is not a Texel backup.") }
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(BackupManifest.self, from: data)
        guard manifest.format <= BackupManifest.currentFormat else { throw SyncProblem("This backup was made by a newer version of Texel. Update Texel to restore it.") }
        return manifest
    }

    /// Replaces this device's saves with the backup's. A save belongs to a game by library ID: it goes to the same
    /// game on this device, found by ID or else by console, file name and size, or to the game the backup brings.
    /// Call it only after the player has agreed to replace their saves, and add `newGames` to the library after.
    static func restore(_ url: URL, support: URL, gamesDirectory: URL, localGames: [Game],
                        status: (String) -> Void = { _ in }) throws -> BackupRestoreResult {
        let fm = FileManager.default
        let archive = try Archive(url: url, accessMode: .read)
        let manifest = try manifest(in: archive)
        var result = BackupRestoreResult()

        // Which local game each backed-up game's saves belong to.
        var map: [UUID: UUID] = [:]
        var bring: [Game] = []
        var usedIDs = Set(localGames.map(\.id))
        let packed = Set(archive.compactMap { entry -> String? in
            guard entry.path.hasPrefix(gamesPrefix) else { return nil }
            return entry.path.dropFirst(gamesPrefix.count).split(separator: "/").first.map(String.init)
        })
        for game in manifest.games {
            if localGames.contains(where: { $0.id == game.id }) { map[game.id] = game.id; continue }
            if let match = localGames.first(where: { $0.system == game.system && $0.fileName == game.fileName && $0.sizeBytes == game.sizeBytes }) {
                map[game.id] = match.id
                continue
            }
            guard manifest.includesGames, SyncedGame.safePath(game.folder), !game.folder.contains("/"), packed.contains(game.folder) else { continue }
            var copy = game
            copy.folder = UUID().uuidString
            if usedIDs.contains(copy.id) { copy.id = UUID() }
            usedIDs.insert(copy.id)
            map[game.id] = copy.id
            bring.append(copy)
        }

        let staging = support.appendingPathComponent(".texel-restore-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let wantedGames = Set(bring.compactMap { new in manifest.games.first { map[$0.id] == new.id }?.folder })
        status("Reading backup")
        for entry in archive {
            try Task.checkCancellation()
            let path = entry.path
            guard path != manifestName else { continue }
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            guard SyncedGame.safePath(trimmed), entry.type != .symlink else { throw SyncProblem("This backup contains an invalid file name.") }
            if trimmed.hasPrefix(gamesPrefix) {
                guard let folder = trimmed.dropFirst(gamesPrefix.count).split(separator: "/").first, wantedGames.contains(String(folder)) else { continue }
            } else if !trimmed.hasPrefix(supportPrefix) { continue }
            let target = staging.appendingPathComponent(trimmed)
            if entry.type == .directory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = try archive.extract(entry, to: target)
            }
        }

        status("Restoring saves")
        let known = Set(manifest.games.map(\.id))
        for item in manifest.items {
            try Task.checkCancellation()
            guard allowed(item) else { continue }
            // Saves of games that were no longer in the backed-up library keep their ID, as they were on that device.
            guard let destination = remap(item, { known.contains($0) ? map[$0] : $0 }) else { result.skipped += 1; continue }
            guard allowed(destination) else { continue }
            let source = staging.appendingPathComponent(supportPrefix + item)
            guard fm.fileExists(atPath: source.path) else { continue }
            let target = support.appendingPathComponent(destination)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.moveItem(at: source, to: target)
            result.restored += 1
        }

        try fm.createDirectory(at: gamesDirectory, withIntermediateDirectories: true)
        for game in bring {
            guard let original = manifest.games.first(where: { map[$0.id] == game.id }) else { continue }
            let source = staging.appendingPathComponent(gamesPrefix + original.folder, isDirectory: true)
            guard fm.fileExists(atPath: source.appendingPathComponent(game.fileName).path) else { continue }
            try fm.moveItem(at: source, to: gamesDirectory.appendingPathComponent(game.folder, isDirectory: true))
            result.newGames.append(game)
        }
        return result
    }

    /// Moves a library ID in a save path ("States/<id>", "Saves/<id>.sav", "GameSystems/<id>/…") to the matching
    /// local game. Nil when the path names a game this device will not have.
    static func remap(_ path: String, _ resolve: (UUID) -> UUID?) -> String? {
        var parts = path.components(separatedBy: "/")
        for (index, part) in parts.enumerated() {
            let head = String(part.prefix(36))
            guard head.count == 36, part.count == 36 || part.dropFirst(36).hasPrefix("."), let id = UUID(uuidString: head) else { continue }
            guard let local = resolve(id) else { return nil }
            parts[index] = local.uuidString + part.dropFirst(36)
        }
        return parts.joined(separator: "/")
    }
}
