import Foundation

/// What a Wii U file or folder holds, read from its own metadata without the core: a game, or a game's update or DLC.
///
/// Wii U dumps often come as separate folders or archives for the game, its update and its DLC. Imported as library
/// games, an update or a DLC can only fail to start, because the Wii U core needs the game itself to run them. So the
/// importer installs them where the core looks for a game's update and DLC (`addOnsDirectory`, read by Texel's core
/// patch 0006), and only the game goes into the library.
enum WiiUContent {
    enum Kind: Equatable {
        case game
        case update(base: UInt64)
        case dlc(base: UInt64)

        var base: UInt64? {
            switch self {
            case .game: nil
            case .update(let base), .dlc(let base): base
            }
        }
    }

    /// `<core storage>/mlc01/texel-addons`: one folder per game (its base title ID in 16 lowercase hex digits), holding
    /// one entry per update or DLC exactly as it was imported (a .wua, an unpacked folder or an encrypted folder).
    static var addOnsDirectory: URL {
        WiiUSession.storageURL.appendingPathComponent("mlc01/texel-addons", isDirectory: true)
    }

    static func hex(_ titleID: UInt64) -> String { String(format: "%016llx", titleID) }

    /// The game a title belongs to: an update (0005000E) or DLC (0005000C) title ID with its type byte cleared.
    static func baseTitleID(_ titleID: UInt64) -> UInt64 {
        let high = titleID >> 32
        guard high == 0x0005_000E || high == 0x0005_000C else { return titleID }
        return 0x0005_0000_0000_0000 | (titleID & 0xFFFF_FFFF)
    }

    static func kind(ofTitle titleID: UInt64) -> Kind {
        switch titleID >> 32 {
        case 0x0005_000E: .update(base: baseTitleID(titleID))
        case 0x0005_000C: .dlc(base: baseTitleID(titleID))
        default: .game
        }
    }

    /// What `item` holds. `item` is the game folder (unpacked or encrypted), its `title.tmd`, an .rpx inside `code`, or a
    /// .wua. Nil when the title ID can't be read; a loose homebrew .rpx is a game.
    static func kind(of item: URL) -> Kind? {
        let ids = titleIDs(in: item)
        guard !ids.isEmpty else { return nil }
        if ids.contains(where: { kind(ofTitle: $0) == .game }) { return .game }
        return kind(ofTitle: ids[0])
    }

    /// Every title ID `item` holds: one for a folder, all of them for a .wua (a game, its update and DLC can share one).
    static func titleIDs(in item: URL) -> [UInt64] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: item.path, isDirectory: &isDirectory) else { return [] }
        if isDirectory.boolValue { return titleID(inFolder: item).map { [$0] } ?? [] }
        switch item.pathExtension.lowercased() {
        case "wua": return wuaTitles(item)?.map(\.id) ?? []
        case "tmd": return tmdTitleID(item).map { [$0] } ?? []
        case "rpx":
            let code = item.deletingLastPathComponent()
            guard code.lastPathComponent.lowercased() == "code" else { return [] }
            return titleID(inFolder: code.deletingLastPathComponent()).map { [$0] } ?? []
        default: return []
        }
    }

    /// An unpacked game folder's `code/app.xml`, or an encrypted game folder's `title.tmd`.
    static func titleID(inFolder folder: URL) -> UInt64? {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        if let tmd = items.first(where: { $0.lastPathComponent.lowercased() == "title.tmd" }) { return tmdTitleID(tmd) }
        guard let code = items.first(where: { $0.lastPathComponent.lowercased() == "code" }) else { return nil }
        let files = (try? FileManager.default.contentsOfDirectory(at: code, includingPropertiesForKeys: nil)) ?? []
        guard let appXML = files.first(where: { $0.lastPathComponent.lowercased() == "app.xml" }),
              let text = try? String(contentsOf: appXML, encoding: .utf8) else { return nil }
        return xmlTitleID(text)
    }

    static func xmlTitleID(_ xml: String) -> UInt64? {
        guard let match = xml.firstMatch(of: /<title_id[^>]*>\s*([0-9A-Fa-f]{16})\s*<\/title_id>/) else { return nil }
        return UInt64(match.1, radix: 16)
    }

    /// The title ID in a TMD: big-endian at 0x18C, after the RSA-2048 signature block.
    static func tmdTitleID(_ url: URL) -> UInt64? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: 0x18C)) != nil, let data = try? handle.read(upToCount: 8), data.count == 8 else { return nil }
        let id = data.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return id >> 48 == 0x0005 ? id : nil
    }

    // MARK: .wua (ZArchive)

    /// ZArchive's footer: six (offset, size) sections, a 32-byte hash, the total size, the version and the magic, big-endian.
    private static let footerSize = 16 * 6 + 32 + 8 + 4 + 4
    private static let footerMagic: UInt32 = 0x169F_52D6

    /// True when the file ends with a ZArchive footer that matches its size: a whole .wua, not one cut short by an
    /// interrupted copy or an iCloud file that isn't downloaded.
    static func isCompleteArchive(_ url: URL) -> Bool {
        footer(url) != nil
    }

    private struct Footer {
        var names: (offset: UInt64, size: UInt64)
        var tree: (offset: UInt64, size: UInt64)
    }

    private static func footer(_ url: URL) -> Footer? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= UInt64(footerSize),
              (try? handle.seek(toOffset: size - UInt64(footerSize))) != nil,
              let data = try? handle.read(upToCount: footerSize), data.count == footerSize else { return nil }
        let bytes = [UInt8](data)
        func u64(_ at: Int) -> UInt64 { bytes[at..<at + 8].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } }
        let magic = bytes[footerSize - 4..<footerSize].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard magic == footerMagic, u64(16 * 6 + 32) == size else { return nil }
        let footer = Footer(names: (u64(32), u64(40)), tree: (u64(48), u64(56)))
        guard footer.names.offset + footer.names.size <= size, footer.tree.offset + footer.tree.size <= size,
              footer.tree.size >= 16, footer.names.size < 64 << 20, footer.tree.size < 256 << 20 else { return nil }
        return footer
    }

    /// The titles in a .wua: its root folders, named "<title ID>_v<version>". Nil when it isn't a complete archive.
    static func wuaTitles(_ url: URL) -> [(id: UInt64, version: UInt16)]? {
        guard let footer = footer(url), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        func read(_ offset: UInt64, _ count: UInt64) -> [UInt8]? {
            guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.read(upToCount: Int(count)),
                  data.count == Int(count) else { return nil }
            return [UInt8](data)
        }
        guard let names = read(footer.names.offset, footer.names.size),
              let tree = read(footer.tree.offset, footer.tree.size) else { return nil }
        func u32(_ at: Int) -> UInt32 { tree[at..<at + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } }
        func name(_ offset: Int) -> String? {
            guard offset < names.count else { return nil }
            // As ZArchiveReader::GetName reads it, extended lengths included. Title folder names are always short.
            var length = Int(names[offset] & 0x7F)
            var start = offset + 1
            if names[offset] & 0x80 != 0 {
                guard start < names.count else { return nil }
                length |= Int(names[offset]) << 7
                start += 1
            }
            guard start + length <= names.count else { return nil }
            return String(decoding: names[start..<start + length], as: UTF8.self)
        }
        // Entry 0 is the root folder: its first child's index and the number of children.
        guard u32(0) & 0x8000_0000 == 0 else { return nil }
        let first = Int(u32(4)), count = Int(u32(8))
        guard first >= 0, count >= 0, (first + count) * 16 <= tree.count else { return nil }
        var titles: [(UInt64, UInt16)] = []
        for index in first..<first + count {
            let flags = u32(index * 16)
            guard flags & 0x8000_0000 == 0, let folder = name(Int(flags & 0x7FFF_FFFF)) else { continue }
            let parts = folder.lowercased().split(separator: "_")
            guard parts.count == 2, parts[0].count == 16, let id = UInt64(parts[0], radix: 16),
                  parts[1].hasPrefix("v"), let version = UInt16(parts[1].dropFirst()) else { continue }
            titles.append((id, version))
        }
        return titles
    }

    // MARK: Installing an update or DLC

    /// Where an update or DLC goes: `<addOnsDirectory>/<base>/<its own title ID>` (plus .wua for an archive), so a newer
    /// copy of the same update replaces the older one.
    static func destination(for item: URL, titleID: UInt64, in root: URL = addOnsDirectory) -> URL {
        let folder = root.appendingPathComponent(hex(baseTitleID(titleID)), isDirectory: true)
        let isArchive = item.pathExtension.lowercased() == "wua"
        return folder.appendingPathComponent(hex(titleID) + (isArchive ? ".wua" : ""), isDirectory: !isArchive)
    }

    /// Moves an update or DLC (a .wua, or the whole folder) to where the core adds it to its game.
    @discardableResult
    static func install(_ item: URL, in root: URL = addOnsDirectory) throws -> URL {
        let ids = titleIDs(in: item)
        guard let id = ids.first(where: { kind(ofTitle: $0) != .game }) else { throw CocoaError(.fileReadCorruptFile) }
        let destination = destination(for: item, titleID: id, in: root)
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: item, to: destination)
        return destination
    }

    // MARK: A game's updates and DLC, for its page

    /// The game a library file is: the game title ID in its .wua, or in the folder its .rpx sits in. Nil when the file
    /// doesn't say (a homebrew .rpx, or a .wua whose game folder is named 0000000000000000_v0).
    static func gameTitleID(of file: URL) -> UInt64? {
        titleIDs(in: file).first { kind(ofTitle: $0) == .game && $0 != 0 }
    }

    /// An update or DLC installed for a game.
    struct InstalledAddOn: Equatable {
        let url: URL
        let titleID: UInt64
        /// The title version: from a .wua's folder name, or from an unpacked folder's code/app.xml.
        let version: UInt16?
        var slot: AddOnSlot { titleID >> 32 == 0x0005_000E ? .update : .dlc }
    }

    /// What is installed for the game `base`, updates first.
    static func installedAddOns(forGame base: UInt64, in root: URL = addOnsDirectory) -> [InstalledAddOn] {
        let folder = root.appendingPathComponent(hex(base), isDirectory: true)
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.compactMap { item -> InstalledAddOn? in
            let name = item.lastPathComponent.lowercased()
            let isArchive = name.hasSuffix(".wua")
            let stem = isArchive ? String(name.dropLast(4)) : name
            guard stem.count == 16, let id = UInt64(stem, radix: 16), kind(ofTitle: id) != .game, baseTitleID(id) == base else { return nil }
            let version = isArchive ? wuaTitles(item)?.first { $0.id == id }?.version : folderVersion(item)
            return InstalledAddOn(url: item, titleID: id, version: version)
        }
        .sorted { ($0.slot == .update ? 0 : 1, $0.titleID) < ($1.slot == .update ? 0 : 1, $1.titleID) }
    }

    /// An unpacked title folder's version, from `<title_version>` in code/app.xml.
    static func folderVersion(_ folder: URL) -> UInt16? {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("code/app.xml"), encoding: .utf8),
              let match = text.firstMatch(of: /<title_version[^>]*>\s*([0-9A-Fa-f]{1,4})\s*<\/title_version>/) else { return nil }
        return UInt16(match.1, radix: 16)
    }

    /// Deletes the game's installed update, or its DLC: files and folders, in every form they were added in.
    static func remove(_ slot: AddOnSlot, forGame base: UInt64, in root: URL = addOnsDirectory) {
        for item in installedAddOns(forGame: base, in: root) where item.slot == slot {
            try? FileManager.default.removeItem(at: item.url)
        }
    }

    /// Checks that `item` (a .wua or a title folder) is `slot` content for the game `base`; returns its title ID. A .wua
    /// that holds the game itself is a game.
    @discardableResult
    static func check(_ item: URL, as slot: AddOnSlot, forGame base: UInt64) throws -> UInt64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory),
              isDirectory.boolValue || item.pathExtension.lowercased() == "wua" else { throw AddOnMismatch.notWiiUContent }
        let ids = titleIDs(in: item)
        guard !ids.isEmpty else { throw AddOnMismatch.unreadable }
        if ids.contains(where: { kind(ofTitle: $0) == .game }) { throw AddOnMismatch.isGame(slot) }
        let wanted: UInt32 = slot == .update ? 0x0005_000E : 0x0005_000C
        guard let id = ids.first(where: { $0 >> 32 == wanted }) else { throw AddOnMismatch.wrongKind(slot) }
        guard baseTitleID(id) == base else { throw AddOnMismatch.otherGame(slot) }
        return id
    }

    /// Installs a checked update or DLC for the game `base`, replacing what that slot held before in any form (a .wua
    /// over a folder, or the reverse). Moves `item`.
    @discardableResult
    static func install(_ item: URL, as slot: AddOnSlot, forGame base: UInt64, in root: URL = addOnsDirectory) throws -> URL {
        let id = try check(item, as: slot, forGame: base)
        for old in installedAddOns(forGame: base, in: root) where old.titleID == id {
            try FileManager.default.removeItem(at: old.url)
        }
        return try install(item, in: root)
    }

    /// Adds a picked .wua or title folder as the game's update or DLC: checks it, copies it into the Wii U storage (with
    /// progress) and installs it as Add games does. Blocks; call it off the main thread. The picked item stays where it was.
    static func add(picked: URL, as slot: AddOnSlot, forGame base: UInt64, in root: URL = addOnsDirectory,
                    progress: @escaping (Double) -> Void) throws {
        try AddOnInstall.withPickedItem(picked) { item in
            try check(item, as: slot, forGame: base)
            let name = item.lastPathComponent
            if item.pathExtension.lowercased() == "wua", !isCompleteArchive(item) {
                throw AddOnInstall.Message(String(format: "%@ is incomplete or damaged: it's shorter than its own header says. Copy it again, or dump it again.".localized, name))
            }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let size = AddOnInstall.size(of: item)
            try AddOnInstall.checkSpace(size, at: root, name: name)
            let staging = try AddOnInstall.stagingFolder(in: root)
            defer { try? FileManager.default.removeItem(at: staging) }
            let staged = staging.appendingPathComponent(name)
            try AddOnInstall.copy(item, to: staged) { progress(size == 0 ? 1 : Double($0) / Double(size)) }
            try install(staged, as: slot, forGame: base, in: root)
        }
    }

    /// The title IDs of the Wii U games in a list of library files, for telling whether an update's game is there. Nil
    /// when one of them doesn't say (some .wua tools name the game's folder 0000000000000000_v0).
    static func gameTitleIDs(_ files: [URL]) -> Set<UInt64>? {
        var games = Set<UInt64>()
        for file in files {
            let ids = titleIDs(in: file).filter { kind(ofTitle: $0) == .game }
            if ids.isEmpty || ids.contains(0) { return nil }
            games.formUnion(ids)
        }
        return games
    }
}
