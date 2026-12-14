import Foundation
import ZIPFoundation

/// One game's own save on the consoles whose engines keep saves as folders: Switch, Wii, Wii U, PSP and Vita (Texel
/// Labs, Save files). Export copies the save into a folder or a zip, laid out the way other emulators and save managers
/// keep it, so it can go straight into one of them. Import finds the save in a folder or zip from any of those layouts
/// and puts it where Texel's engine reads it, after keeping a copy of the current save.
///
/// | Console | In Texel (Application Support) | Exported as |
/// |---|---|---|
/// | Switch | `Switch/bis/user/save/<save ID>/0` (`SwitchSaves`) | a folder of the save's files (Eden, Yuzu, Ryujinx, JKSV) |
/// | Wii | `System/User/Wii/title/<high>/<low>/data` | `title/<high>/<low>/data` (Dolphin's Wii folder) |
/// | Wii U | `WiiU/mlc/mlc01/usr/save/<high>/<low>` | the title's folder with `user` and `meta` (Cemu's mlc01) |
/// | PSP | `System/PSP/SAVEDATA/<game ID>…` | one folder per save (PPSSPP's PSP/SAVEDATA) |
/// | Vita | `System/VitaSaves/<title ID>` | `<title ID>` (Vita3K's ux0/user/00/savedata) |
///
/// Call `install` only while no game is running: an open engine would write its own copy back over the import.
struct GameSaveFolder {
    enum Kind: Equatable {
        /// The game's base title ID ("0100…000").
        case nintendoSwitch(titleID: UInt64)
        /// The full title ID: 00010000 and the game ID's first four letters for a disc, the WAD's own for WiiWare.
        case wii(titleID: UInt64)
        case wiiu(titleID: UInt64)
        /// The disc ID ("ULUS10041"); a game's save folders start with it.
        case psp(gameID: String)
        /// "PCSE00120".
        case vita(titleID: String)
    }

    struct Failure: LocalizedError, Equatable {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message.localized }
        init(format: String, _ argument: String) { errorDescription = String(format: format.localized, argument) }
    }

    /// A save found in a picked folder or zip, copied into a staging folder and ready to install.
    struct Import {
        /// One folder per save to install, already in Texel's layout for the console. PSP may have several.
        let sources: [URL]
        /// What each source replaces or adds: the save folder's name in Texel's storage.
        let names: [String]
        /// The names among `names` that already have a save, which the import replaces.
        let replacing: [String]
        /// The staging folder; delete it when done (`discard`).
        let staging: URL
        func discard() { try? FileManager.default.removeItem(at: staging) }
    }

    let kind: Kind
    /// Application Support (tests pass their own folder).
    let support: URL
    private var fm: FileManager { .default }
    /// How far below the picked folder a save is looked for: enough for a whole emulator folder ("Eden" › nand › user ›
    /// save › 0000000000000000 › <user> › <title> is 6 levels).
    static let searchDepth = 8
    /// No save folder on these consoles comes near this; a bigger pick is a wrong folder.
    static let maximumBytes: Int64 = 1 << 30

    init(kind: Kind, support: URL = URL.applicationSupportDirectory) {
        self.kind = kind
        self.support = support
    }

    // MARK: Which game

    static func supports(_ system: GameSystem) -> Bool {
        [.nintendoSwitch, .wii, .wiiu, .psp, .vita].contains(system)
    }

    /// Reads the game's ID from its file, without keys. `switchTitleID` is the title ID the Switch engine read earlier
    /// (the game's cached information), used when the file name and package don't carry it.
    static func kind(system: GameSystem, file: URL, switchTitleID: String? = nil) -> Kind? {
        switch system {
        case .nintendoSwitch:
            guard let id = SwitchPackage.titleID(of: file) ?? switchTitleID.flatMap({ UInt64($0, radix: 16) }) else { return nil }
            let base = id & ~0x1FFF
            return base == 0 ? nil : .nintendoSwitch(titleID: base)
        case .wii:
            if file.pathExtension.lowercased() == "wad" { return wadTitleID(file).map { .wii(titleID: $0) } }
            let extras = DiscFiles.isDescriptor(file) ? ((try? DiscFiles.companions(of: file)) ?? []) : []
            guard let gameID = GameIdentifier.serial(primary: file, extras: extras, system: .wii) else { return nil }
            return wiiDiscTitleID(gameID: gameID).map { .wii(titleID: $0) }
        case .wiiu:
            return WiiUContent.gameTitleID(of: file).map { .wiiu(titleID: $0) }
        case .psp:
            let id = GameIdentifier.serial(primary: file, extras: [], system: .psp) ?? pbpDiscID(file)
            return id.flatMap { $0.count >= 9 ? .psp(gameID: String($0.prefix(9))) : nil }
        case .vita:
            return VitaContent.at(file).map { .vita(titleID: $0.titleID) }
        default:
            return nil
        }
    }

    /// A Wii disc's title: 00010000, then the first four characters of its game ID ("RMGE01" → 00010000 524d4745).
    static func wiiDiscTitleID(gameID: String) -> UInt64? {
        let bytes = Array(gameID.utf8.prefix(4))
        guard bytes.count == 4 else { return nil }
        return 0x0001_0000_0000_0000 | bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    /// The title ID in a WAD's TMD. The header gives the sizes of the certificates, ticket and TMD, each section
    /// starting on a 64-byte boundary; the TMD keeps the title ID at 0x18C.
    static func wadTitleID(_ file: URL) -> UInt64? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 0x20), header.count == 0x20 else { return nil }
        func be32(_ i: Int) -> UInt64 { header[i ..< i + 4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        func align(_ value: UInt64) -> UInt64 { (value + 0x3F) & ~0x3F }
        let headerSize = be32(0), certificates = be32(8), ticket = be32(0x10), tmd = be32(0x14)
        guard headerSize == 0x20, tmd >= 0x194 else { return nil }
        let tmdStart = align(align(align(headerSize) + certificates) + ticket)
        guard (try? handle.seek(toOffset: tmdStart + 0x18C)) != nil, let id = try? handle.read(upToCount: 8), id.count == 8 else { return nil }
        let value = id.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return value >> 32 == 0x0001_0000 || value >> 32 == 0x0001_0001 || value >> 32 == 0x0001_0004 || value >> 32 == 0x0001_0005 ? value : nil
    }

    /// DISC_ID from the PARAM.SFO at the start of a PSP EBOOT.PBP.
    static func pbpDiscID(_ file: URL) -> String? {
        guard file.pathExtension.lowercased() == "pbp", let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 0x28), header.count == 0x28, header.prefix(4).elementsEqual([0, 0x50, 0x42, 0x50]) else { return nil }
        func le32(_ data: Data, _ i: Int) -> Int { Int(data[i]) | Int(data[i + 1]) << 8 | Int(data[i + 2]) << 16 | Int(data[i + 3]) << 24 }
        let start = le32(header, 8), end = le32(header, 12)
        guard end > start, end - start <= 64 << 10, (try? handle.seek(toOffset: UInt64(start))) != nil,
              let sfo = try? handle.read(upToCount: end - start) else { return nil }
        return sfoString(sfo, key: "DISC_ID")
    }

    /// A text value from a PARAM.SFO.
    static func sfoString(_ sfo: Data, key wanted: String) -> String? {
        let bytes = [UInt8](sfo)
        guard bytes.count >= 20, bytes.prefix(4).elementsEqual([0, 0x50, 0x53, 0x46]) else { return nil }
        func le(_ i: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(bytes[i + $1]) << (8 * $1) } }
        let keys = le(8, 4), values = le(12, 4), count = le(16, 4)
        guard count < 256, 20 + count * 16 <= bytes.count else { return nil }
        for entry in 0..<count {
            let at = 20 + entry * 16
            let keyStart = keys + le(at, 2), length = le(at + 4, 4), valueStart = values + le(at + 12, 4)
            guard keyStart < bytes.count, valueStart + length <= bytes.count else { return nil }
            let key = String(decoding: bytes[keyStart...].prefix { $0 != 0 }, as: UTF8.self)
            if key == wanted {
                let text = String(decoding: bytes[valueStart ..< valueStart + length].prefix { $0 != 0 }, as: UTF8.self)
                return GameIdentifier.normalizedSerial(text)
            }
        }
        return nil
    }

    // MARK: Where the save is

    private static func hex8(_ value: UInt64) -> String { String(format: "%08x", UInt32(truncatingIfNeeded: value)) }
    private static func hex16(_ value: UInt64) -> String { String(format: "%016llx", value) }

    /// The game's ID as players see it in other emulators.
    var displayID: String {
        switch kind {
        case .nintendoSwitch(let id), .wii(let id), .wiiu(let id): String(format: "%016llX", id)
        case .psp(let id), .vita(let id): id
        }
    }

    /// The folders that hold the game's save in Texel's storage now; empty when the game hasn't saved.
    func currentFolders() -> [URL] {
        let folders: [URL]
        switch kind {
        case .nintendoSwitch(let id):
            folders = switchSlot(id).map { [$0.save.contents] } ?? []
        case .wii(let id):
            folders = [wiiFolder(id)]
        case .wiiu(let id):
            folders = [wiiuFolder(id)]
        case .psp(let gameID):
            let root = support.appending(path: "System/PSP/SAVEDATA", directoryHint: .isDirectory)
            folders = visibleChildren(root).filter { isDirectory($0) && $0.lastPathComponent.uppercased().hasPrefix(gameID) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        case .vita(let id):
            folders = [vitaFolder(id)]
        }
        return folders.filter { isDirectory($0) && !visibleChildren($0).isEmpty }
    }

    var hasSave: Bool { !currentFolders().isEmpty }

    /// The Switch save for the title, from the first user that has one.
    private func switchSlot(_ titleID: UInt64) -> (slot: String, save: SwitchSaves.Save)? {
        let prefix = Self.hex16(titleID) + "/"
        guard let saves = try? SwitchSaves.saves(in: support) else { return nil }
        return saves.filter { $0.key.hasPrefix(prefix) }.sorted { $0.key < $1.key }.first.map { ($0.key, $0.value) }
    }

    private func wiiFolder(_ id: UInt64) -> URL {
        support.appending(path: "System/User/Wii/title/\(Self.hex8(id >> 32))/\(Self.hex8(id))/data", directoryHint: .isDirectory)
    }

    private func wiiuFolder(_ id: UInt64) -> URL {
        support.appending(path: "WiiU/mlc/mlc01/usr/save/\(Self.hex8(id >> 32))/\(Self.hex8(id))", directoryHint: .isDirectory)
    }

    private func vitaFolder(_ id: String) -> URL {
        support.appending(path: "System/VitaSaves/\(id)", directoryHint: .isDirectory)
    }

    // MARK: Export

    /// Copies the save into a new temporary folder named after the game, in the layout the table above gives, and
    /// zips it when `zipped`. Returns the folder or zip; delete its parent folder when the export is done.
    func export(named title: String, zipped: Bool) throws -> URL {
        let sources = currentFolders()
        guard !sources.isEmpty else { throw Failure("This game has no save yet. Play it and save in the game first.") }
        let safe = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = fm.temporaryDirectory.appending(path: "texel-save-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = parent.appending(path: "\(safe.isEmpty ? displayID : safe) save", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            switch kind {
            case .nintendoSwitch, .wiiu:
                try fm.copyItem(at: sources[0], to: folder)
            case .wii(let id):
                let inner = folder.appending(path: "title/\(Self.hex8(id >> 32))/\(Self.hex8(id))", directoryHint: .isDirectory)
                try fm.createDirectory(at: inner, withIntermediateDirectories: true)
                try fm.copyItem(at: sources[0], to: inner.appending(path: "data", directoryHint: .isDirectory))
            case .psp:
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                for source in sources { try fm.copyItem(at: source, to: folder.appending(path: source.lastPathComponent)) }
            case .vita(let id):
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.copyItem(at: sources[0], to: folder.appending(path: id, directoryHint: .isDirectory))
            }
            guard zipped else { return folder }
            let zip = parent.appending(path: folder.lastPathComponent + ".zip")
            try fm.zipItem(at: folder, to: zip, shouldKeepParent: true)
            try fm.removeItem(at: folder)
            return zip
        } catch {
            try? fm.removeItem(at: parent)
            throw error
        }
    }

    // MARK: Import

    /// Copies `picked` (a folder, a zip, or for Switch, Wii and Vita a single save file) into a staging folder and
    /// finds this game's save in it. Throws when there is no save for this game inside, or one for another game.
    func prepareImport(from picked: URL) throws -> Import {
        let staging = fm.temporaryDirectory.appending(path: "texel-save-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let root = try stage(picked, in: staging)
            try checkSize(root)
            let found = try resolve(root, staging: staging)
            guard !found.isEmpty else { throw Failure("No save for this game was found there.") }
            for source in found where visibleChildren(source.url).isEmpty { throw Failure("That folder is empty.") }
            let names = found.map(\.name)
            let existing = Set(currentFolders().map(\.lastPathComponent))
            let replacing: [String]
            switch kind {
            case .psp: replacing = names.filter { existing.contains($0) }
            default: replacing = hasSave ? names : []
            }
            return Import(sources: found.map(\.url), names: names, replacing: replacing, staging: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// Puts the prepared save in place. The current save is kept in `SaveImportBackups` (one copy per game, the last
    /// one replaced) and put back if the copy fails.
    func install(_ prepared: Import) throws {
        defer { prepared.discard() }
        try backUp()
        switch kind {
        case .nintendoSwitch(let id):
            // Only the Switch engine adds a save to its index, the first time the game saves.
            guard let slot = switchSlot(id)?.slot,
                  try SwitchSaves.install(slot, from: prepared.sources[0], in: support) else {
                throw Failure("Play the game and save in it first, then import.")
            }
        case .wii(let id):
            try replace(wiiFolder(id), with: prepared.sources[0])
        case .wiiu(let id):
            try replace(wiiuFolder(id), with: prepared.sources[0])
        case .psp:
            let root = support.appending(path: "System/PSP/SAVEDATA", directoryHint: .isDirectory)
            for (source, name) in zip(prepared.sources, prepared.names) {
                try replace(root.appending(path: name, directoryHint: .isDirectory), with: source)
            }
        case .vita(let id):
            try replace(vitaFolder(id), with: prepared.sources[0])
        }
    }

    /// Where the copy of the save an import replaced is kept.
    var backupFolder: URL {
        let name: String
        switch kind {
        case .nintendoSwitch: name = "Switch"
        case .wii: name = "Wii"
        case .wiiu: name = "WiiU"
        case .psp: name = "PSP"
        case .vita: name = "Vita"
        }
        return support.appending(path: "SaveImportBackups/\(name)/\(displayID)", directoryHint: .isDirectory)
    }

    private func backUp() throws {
        let current = currentFolders()
        guard !current.isEmpty else { return }
        let backup = backupFolder
        let fresh = backup.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
        do {
            for folder in current { try fm.copyItem(at: folder, to: fresh.appending(path: folder.lastPathComponent)) }
            if fm.fileExists(atPath: backup.path) { try fm.removeItem(at: backup) }
            try fm.moveItem(at: fresh, to: backup)
        } catch {
            try? fm.removeItem(at: fresh)
            throw error
        }
    }

    /// Replaces `target` with a copy of `source`, putting the old folder back if the copy fails.
    private func replace(_ target: URL, with source: URL) throws {
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let copy = parent.appending(path: ".texel-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: copy) }
        try fm.copyItem(at: source, to: copy)
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: copy, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: copy, to: target)
        }
    }

    // MARK: Finding the save in a pick

    /// Copies or unzips the pick into `staging` and returns the folder to search.
    private func stage(_ picked: URL, in staging: URL) throws -> URL {
        guard let values = try? picked.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), values.isSymbolicLink != true else {
            throw Failure("The save couldn’t be read.")
        }
        // The picked folder keeps its name: it can be the title's own folder ("PCSE00120", Cemu's "10145c00").
        if values.isDirectory == true {
            let copy = staging.appending(path: picked.lastPathComponent, directoryHint: .isDirectory)
            try fm.copyItem(at: picked, to: copy)
            return copy
        }
        let root = staging.appending(path: "picked", directoryHint: .isDirectory)
        if ArchiveKind.detect(picked) == .zip {
            try fm.unzipItem(at: picked, to: root)
            // Zips made by Finder, Files or Texel keep the folder they were made from.
            for junk in ["__MACOSX"] { try? fm.removeItem(at: root.appending(path: junk)) }
            let children = visibleChildren(root)
            if children.count == 1, isDirectory(children[0]) { return children[0] }
            return root
        }
        switch kind {
        case .nintendoSwitch, .wii, .vita:
            // A game whose save is one file.
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try fm.copyItem(at: picked, to: root.appending(path: picked.lastPathComponent))
            return root
        case .wiiu, .psp:
            throw Failure("Choose the save’s folder, or a zip of it.")
        }
    }

    private func checkSize(_ root: URL) throws {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isSymbolicLinkKey]
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: keys) else { return }
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { throw Failure("The save couldn’t be read.") }
            total += Int64(values.fileSize ?? 0)
            if total > Self.maximumBytes { throw Failure("That folder is too big to be a save.") }
        }
    }

    /// The save folders in the staged pick, in Texel's layout, with the name each one has in Texel's storage.
    private func resolve(_ root: URL, staging: URL) throws -> [(url: URL, name: String)] {
        switch kind {
        case .nintendoSwitch(let id):
            let mine = Self.hex16(id)
            let picked = root.lastPathComponent.lowercased()
            if picked == mine { return [(root, mine)] }
            if Self.isSwitchTitle(picked) { throw Failure(format: "That save is for another game (%@).", picked.uppercased()) }
            // Eden and Yuzu: nand/user/save/0000000000000000/<user ID>/<title ID>; a JKSV or Texel export is the files.
            if let folder = find(in: root, depth: Self.searchDepth, where: { $0.lastPathComponent.lowercased() == mine }) {
                return [(folder, mine)]
            }
            if let other = find(in: root, depth: Self.searchDepth, where: { Self.isSwitchTitle($0.lastPathComponent) }) {
                throw Failure(format: "That save is for another game (%@).", other.lastPathComponent.uppercased())
            }
            // A NAND or save tree without this game's save is not a save to copy whole.
            if containsTree(root, named: ["nand", "bis", "0000000000000000"]) { throw Failure("No save for this game was found there.") }
            // Ryujinx's own save folder: the committed files are in 0.
            let committed = root.appending(path: "0", directoryHint: .isDirectory)
            if isDirectory(committed), fm.fileExists(atPath: root.appending(path: "ExtraData0").path) { return [(committed, mine)] }
            return [(root, mine)]

        case .wii(let id):
            let low = Self.hex8(id)
            // Dolphin: Wii/title/00010000/<low>/data.
            if let title = find(in: root, depth: Self.searchDepth, where: { $0.lastPathComponent.lowercased() == low && isDirectory($0.appending(path: "data")) }) {
                return [(title.appending(path: "data", directoryHint: .isDirectory), "data")]
            }
            if let other = find(in: root, depth: Self.searchDepth, where: {
                ConsoleSave.Component.hex(8).matches($0.lastPathComponent) && isDirectory($0.appending(path: "data"))
                    && ConsoleSave.Component.hex(8).matches($0.deletingLastPathComponent().lastPathComponent)
            }) {
                throw Failure(format: "That save is for another game (%@).", Self.wiiGameID(other.lastPathComponent))
            }
            if containsTree(root, named: ["title", "wii"]) { throw Failure("No save for this game was found there.") }
            let data = root.appending(path: "data", directoryHint: .isDirectory)
            if isDirectory(data) { return [(data, "data")] }
            return [(root, "data")]

        case .wiiu(let id):
            let low = Self.hex8(id)
            func isSave(_ url: URL) -> Bool { isDirectory(url.appending(path: "user")) }
            // Cemu: mlc01/usr/save/<high>/<low> holds user and meta.
            if isSave(root), !ConsoleSave.Component.hex(8).matches(root.lastPathComponent) || root.lastPathComponent.lowercased() == low {
                return [(root, low)]
            }
            if let folder = find(in: root, depth: Self.searchDepth, where: { $0.lastPathComponent.lowercased() == low && isSave($0) }) {
                return [(folder, low)]
            }
            if let other = find(in: root, depth: Self.searchDepth, where: { ConsoleSave.Component.hex(8).matches($0.lastPathComponent) && isSave($0) }) {
                throw Failure(format: "That save is for another game (%@).", other.lastPathComponent.uppercased())
            }
            if let folder = find(in: root, depth: 3, where: isSave) { return [(folder, low)] }
            // SaveMii and similar: the user folder's contents (common, 80000001…) with meta beside them.
            let children = visibleChildren(root)
            guard children.contains(where: { isDirectory($0) && Self.isWiiUUserFolder($0.lastPathComponent) }) else {
                throw Failure("This doesn’t look like a Wii U save. Choose the game’s save folder, with user and meta inside, as Cemu keeps it.")
            }
            let rebuilt = staging.appending(path: "wiiu", directoryHint: .isDirectory)
            let user = rebuilt.appending(path: "user", directoryHint: .isDirectory)
            try fm.createDirectory(at: user, withIntermediateDirectories: true)
            for child in children {
                let name = child.lastPathComponent
                try fm.moveItem(at: child, to: (name.lowercased() == "meta" ? rebuilt : user).appending(path: name))
            }
            return [(rebuilt, low)]

        case .psp(let gameID):
            func isSave(_ url: URL) -> Bool {
                visibleChildren(url).contains { $0.lastPathComponent.uppercased() == "PARAM.SFO" }
            }
            var found: [(url: URL, name: String)] = []
            var others: [String] = []
            for folder in [root] + allFolders(in: root, depth: Self.searchDepth) where isSave(folder) {
                let name = folder.lastPathComponent
                if name.uppercased().hasPrefix(gameID) {
                    if !found.contains(where: { $0.name == name }) { found.append((folder, name)) }
                } else {
                    others.append(String(name.prefix(9)).uppercased())
                }
            }
            if found.isEmpty, let other = others.first {
                throw Failure(format: "That save is for another game (%@).", other)
            }
            if found.isEmpty { throw Failure("No PSP save folders were found there. Each one holds a PARAM.SFO file.") }
            return found.sorted { $0.name < $1.name }

        case .vita(let id):
            let picked = root.lastPathComponent.uppercased()
            if picked == id.uppercased() { return [(root, id)] }
            if Self.isVitaTitle(picked) { throw Failure(format: "That save is for another game (%@).", picked) }
            if let folder = find(in: root, depth: Self.searchDepth, where: { $0.lastPathComponent.uppercased() == id.uppercased() }) {
                return [(folder, id)]
            }
            if let other = find(in: root, depth: Self.searchDepth, where: { Self.isVitaTitle($0.lastPathComponent) }) {
                throw Failure(format: "That save is for another game (%@).", other.lastPathComponent.uppercased())
            }
            if containsTree(root, named: ["ux0", "savedata"]) { throw Failure("No save for this game was found there.") }
            return [(root, id)]
        }
    }

    /// Whether the pick holds another emulator's storage (a folder with one of `names` near the top) rather than one
    /// save: copied whole, it would bury the save where the game can't see it.
    private func containsTree(_ root: URL, named names: Set<String>) -> Bool {
        allFolders(in: root, depth: 3).contains { names.contains($0.lastPathComponent.lowercased()) }
    }

    static func isSwitchTitle(_ name: String) -> Bool {
        ConsoleSave.Component.hex(16).matches(name) && name.hasPrefix("01")
    }

    /// "PCSE00120", "NPEB01234".
    static func isVitaTitle(_ name: String) -> Bool {
        let bytes = Array(name.uppercased().utf8)
        return bytes.count == 9 && bytes.prefix(4).allSatisfy { (65...90).contains($0) } && bytes.suffix(5).allSatisfy { (48...57).contains($0) }
    }

    /// A Wii U account folder ("80000001") or the shared one ("common").
    static func isWiiUUserFolder(_ name: String) -> Bool {
        name.lowercased() == "common" || (ConsoleSave.Component.hex(8).matches(name) && name.hasPrefix("8"))
    }

    /// "524d4745" → "RMGE", for messages; the hex itself when it isn't letters and digits.
    static func wiiGameID(_ low: String) -> String {
        guard let value = UInt32(low, radix: 16) else { return low }
        let bytes = (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) }
        return bytes.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) ? String(decoding: bytes, as: UTF8.self) : low.uppercased()
    }

    // MARK: Files

    private func isDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    private func visibleChildren(_ folder: URL) -> [URL] {
        ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.lastPathComponent != "__MACOSX" }
    }

    /// Every folder under `root`, breadth first (nearest first), at most `depth` levels down.
    private func allFolders(in root: URL, depth: Int) -> [URL] {
        var result: [URL] = []
        var level = [root]
        for _ in 0..<depth {
            level = level.flatMap { visibleChildren($0).filter(isDirectory) }.sorted { $0.path < $1.path }
            if level.isEmpty { break }
            result += level
        }
        return result
    }

    /// The first folder that matches: `root` itself, then the nearest below it.
    private func find(in root: URL, depth: Int, where match: (URL) -> Bool) -> URL? {
        ([root] + allFolders(in: root, depth: depth)).first(where: match)
    }
}
