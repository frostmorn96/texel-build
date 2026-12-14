import Foundation

/// Tells a Switch game package from its update or add-on content (DLC), and installs both where the Switch core
/// looks for them. Some eShop base packages ("sparse" ones, such as Hollow Knight v327680) keep part of the
/// program only in the update, so they don't start until it is installed.
enum SwitchPackage {
    enum Kind: Equatable {
        case game
        /// An update; `base` is the title ID of the game it belongs to.
        case update(base: UInt64)
        /// Add-on content (DLC); `base` is the title ID of the game it belongs to.
        case addOn(base: UInt64)
    }

    /// What a package holds, from its title ID (see `identify`). Nil when it can't be read, which is treated as a game,
    /// as before. Used for .nsp and .xci; an .nsz or .xcz is converted to one of those first.
    static func kind(of url: URL, engine: SwitchContentMetaReading? = contentMetaReader) -> Kind? {
        identify(url, engine: engine)?.kind
    }

    /// A package's own title ID and what it is, read in this order:
    /// 1. the file name ("Game [0100633007D48800][v589824].nsp");
    /// 2. the ticket's name inside an .nsp;
    /// 3. a `<id>.cnmt.xml` inside an .nsp, which some dump tools add;
    /// 4. with the player's own keys: the header of the package's meta NCA (.nsp), then the Switch engine's
    ///    content meta reader (.nsp and .xci, when the engine has the call).
    /// A renamed update with no ticket or XML used to be imported as a second copy of its game (Primal Planet, Dec 2026).
    static func identify(_ url: URL, engine: SwitchContentMetaReading? = contentMetaReader) -> (titleID: UInt64, kind: Kind)? {
        let ext = url.pathExtension.lowercased()
        guard ext == "nsp" || ext == "xci" else { return nil }
        guard let id = titleID(of: url) ?? engine?.titleID(of: url) else { return nil }
        return (id, kind(forTitleID: id))
    }

    /// Reads a package's title ID with the Switch engine. Tests put a stand-in here.
    nonisolated(unsafe) static var contentMetaReader: SwitchContentMetaReading? = SwitchKeyedContentMeta()

    /// Switch title IDs: a game's ID is a multiple of 0x2000, its update adds 0x800 and its add-ons 0x1001 and up
    /// ("…D48000", "…D48800", "…D49001").
    static func kind(forTitleID id: UInt64) -> Kind {
        switch id & 0x1FFF {
        case 0x000: .game
        case 0x800: .update(base: id & ~0x1FFF)
        default: .addOn(base: id & ~0x1FFF)
        }
    }

    /// The title ID from what can be read without keys: the file name, then the ticket's name or a cnmt.xml inside.
    static func titleID(of url: URL) -> UInt64? {
        if let id = titleID(inName: url.lastPathComponent) { return id }
        let entries = packageEntries(url)
        if let id = entries.lazy.compactMap({ titleID(inTicketName: $0.name) }).first { return id }
        if let xml = entries.first(where: { $0.name.lowercased().hasSuffix(".cnmt.xml") }), xml.size > 0, xml.size < 1 << 20,
           let data = read(url, offset: xml.offset, count: Int(xml.size)),
           let id = titleID(inContentMetaXML: String(decoding: data, as: UTF8.self)) {
            return id
        }
        return nil
    }

    /// Dump tools name packages like "Game [0100633007D48800][v589824].nsp".
    static func titleID(inName name: String) -> UInt64? {
        guard let match = name.range(of: #"\[(01[0-9A-Fa-f]{14})\]"#, options: .regularExpression) else { return nil }
        return UInt64(name[match].dropFirst().dropLast(), radix: 16)
    }

    /// A ticket is named after its rights ID, which starts with the title ID: "0100633007d488000000000000000005.tik".
    static func titleID(inTicketName name: String) -> UInt64? {
        guard name.lowercased().hasSuffix(".tik"), name.count == 36 else { return nil }
        return UInt64(name.prefix(16), radix: 16)
    }

    /// The package's own title ID in a cnmt.xml: the first `<Id>` (its contents' IDs come later, inside `<Content>`),
    /// checked against `<Type>` (Application, Patch or AddOnContent) when that is there.
    static func titleID(inContentMetaXML xml: String) -> UInt64? {
        guard let match = xml.firstMatch(of: /<Id>\s*(?:0x)?([0-9A-Fa-f]{16})\s*<\/Id>/),
              let id = UInt64(match.1, radix: 16), id != 0 else { return nil }
        if let type = xml.firstMatch(of: /<Type>\s*([A-Za-z]+)\s*<\/Type>/)?.1 {
            let expected: Kind? = switch type.lowercased() {
            case "application": .game
            case "patch": .update(base: id & ~0x1FFF)
            case "addoncontent": .addOn(base: id & ~0x1FFF)
            default: nil
            }
            guard expected == nil || expected == kind(forTitleID: id) else { return nil }
        }
        return id
    }

    /// The file names inside an .nsp, which is a PFS0 container with a plain header.
    static func packageFileNames(_ url: URL) -> [String] {
        packageEntries(url).map(\.name)
    }

    /// The entries of a PFS0 container: name, and offset (from the file's start) and size of the data.
    static func packageEntries(_ url: URL) -> [(name: String, offset: UInt64, size: UInt64)] {
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 16), header.count == 16,
              header.prefix(4) == Data("PFS0".utf8) else { return [] }
        func u32(_ data: Data, _ at: Int) -> Int {
            data.subdata(in: at..<at + 4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        }
        func u64(_ data: Data, _ at: Int) -> UInt64 {
            data.subdata(in: at..<at + 8).withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
        }
        let count = u32(header, 4), tableSize = u32(header, 8)
        guard count > 0, count < 4096, tableSize < 1 << 20,
              let body = try? file.read(upToCount: count * 24 + tableSize), body.count == count * 24 + tableSize else { return [] }
        let table = body.subdata(in: count * 24..<body.count)
        let dataStart = UInt64(16 + count * 24 + tableSize)
        return (0..<count).compactMap { index in
            let start = u32(body, index * 24 + 16)
            guard start < table.count else { return nil }
            let end = table[start...].firstIndex(of: 0) ?? table.endIndex
            guard let name = String(data: table.subdata(in: start..<end), encoding: .utf8) else { return nil }
            let (offset, overflow) = dataStart.addingReportingOverflow(u64(body, index * 24))
            return overflow ? nil : (name, offset, u64(body, index * 24 + 8))
        }
    }

    private static func read(_ url: URL, offset: UInt64, count: Int) -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: count), data.count == count else { return nil }
        return data
    }

    /// Whether an .nsp holds every byte its header lists: false when the file ends before its last entry (an
    /// interrupted download or copy), nil when it isn't an .nsp Texel can read. A player's 3.25 GiB "Super Mario
    /// Galaxy" .nsp (2 Dec 2026) imported fine and then failed in the engine with a signature error.
    static func isComplete(_ url: URL) -> Bool? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 16), header.count == 16,
              header.prefix(4) == Data("PFS0".utf8) else { return nil }
        func u32(_ data: Data, _ at: Int) -> UInt64 {
            data.subdata(in: at..<at + 4).withUnsafeBytes { UInt64(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        }
        func u64(_ data: Data, _ at: Int) -> UInt64 {
            data.subdata(in: at..<at + 8).withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
        }
        let count = Int(u32(header, 4)), tableSize = Int(u32(header, 8))
        guard count > 0, count < 4096, tableSize < 1 << 20,
              let entries = try? file.read(upToCount: count * 24), entries.count == count * 24,
              let size = try? file.seekToEnd() else { return nil }
        let dataStart = UInt64(16 + count * 24 + tableSize)
        let end = (0..<count).reduce(dataStart) { end, index in
            let (offset, length) = (u64(entries, index * 24), u64(entries, index * 24 + 8))
            let (sum, overflow) = offset.addingReportingOverflow(length)
            return overflow ? UInt64.max : max(end, dataStart &+ sum)
        }
        return size >= end
    }

    // MARK: Installing updates

    static func metadataURL(forGame base: UInt64, in data: URL = SwitchCore.dataDirectory) -> URL {
        data.appending(path: "games/\(hex(base))/updates.json")
    }

    /// The name the update's file had when it was added, kept for the game's page (the file itself is renamed).
    private static func updateNameURL(forGame base: UInt64, in data: URL) -> URL {
        data.appending(path: "games/\(hex(base))/update-name.txt")
    }

    /// Moves the update into Texel's Switch folder and points the game at it, replacing any earlier update.
    static func installUpdate(_ file: URL, base: UInt64, in data: URL = SwitchCore.dataDirectory) throws {
        let fm = FileManager.default
        let folder = data.appending(path: "updates", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(hex(base)).nsp"
        let destination = folder.appending(path: name)
        let original = file.lastPathComponent
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: file, to: destination)
        // The core reads this with snake_case names and joins the path to its data folder.
        let relative = "updates/\(name)"
        let metadata = try JSONSerialization.data(withJSONObject: ["selected": relative, "paths": [relative]],
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let url = metadataURL(forGame: base, in: data)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try metadata.write(to: url, options: .atomic)
        try? Data(original.utf8).write(to: updateNameURL(forGame: base, in: data), options: .atomic)
        postUpdateChange(base: base, data: data)
    }

    /// Posted, on the thread that made the change, when a game's update is installed, replaced or removed. userInfo:
    /// "base" (the game's base title ID, UInt64) and "data" (the Switch data folder, URL). The game's information
    /// (`SwitchGameInfoLoader`) is read again after it, so its version is the updated game's.
    static let updateDidChange = Notification.Name("app.texel.switch-update-did-change")

    private static func postUpdateChange(base: UInt64, data: URL) {
        NotificationCenter.default.post(name: updateDidChange, object: nil, userInfo: ["base": base, "data": data])
    }

    struct InstalledUpdate: Equatable {
        let file: URL
        /// The file name it was added under ("Game [0100…800][v65536].nsp"); nil for updates added before 1.0.5.
        let name: String?
    }

    /// The update the game starts with, if its file is still there.
    static func installedUpdate(forGame base: UInt64, in data: URL = SwitchCore.dataDirectory) -> InstalledUpdate? {
        guard let json = try? Data(contentsOf: metadataURL(forGame: base, in: data)),
              let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let selected = object["selected"] as? String, !selected.isEmpty else { return nil }
        let file = data.appending(path: selected)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let name = (try? String(contentsOf: updateNameURL(forGame: base, in: data), encoding: .utf8)).flatMap { $0.isEmpty ? nil : $0 }
        return InstalledUpdate(file: file, name: name)
    }

    /// Takes the update off: the game starts as its base version again.
    static func removeUpdate(forGame base: UInt64, in data: URL = SwitchCore.dataDirectory) {
        let fm = FileManager.default
        if let update = installedUpdate(forGame: base, in: data) { try? fm.removeItem(at: update.file) }
        try? fm.removeItem(at: metadataURL(forGame: base, in: data))
        try? fm.removeItem(at: updateNameURL(forGame: base, in: data))
        postUpdateChange(base: base, data: data)
    }

    /// Whether the library holds the game an update or DLC belongs to. Nil when a Switch game in the library has no
    /// readable title ID (an .xci, or a renamed file with no ticket), so Texel can't tell.
    static func libraryHasGame(_ base: UInt64, switchGameFiles: [URL]) -> Bool? {
        var unknown = false
        for file in switchGameFiles {
            guard let id = titleID(of: file) else { unknown = true; continue }
            if id & ~0x1FFF == base { return true }
        }
        return unknown ? nil : false
    }

    // MARK: Installing add-on content (DLC)

    static func addOnListURL(forGame base: UInt64, in data: URL = SwitchCore.dataDirectory) -> URL {
        data.appending(path: "games/\(hex(base))/dlc.json")
    }

    struct AddOnError: LocalizedError {
        var errorDescription: String? { "This DLC package has no content to install.".localized }
    }

    /// Moves a DLC package into Texel's Switch folder and adds it to the game's DLC list, which the core reads when
    /// the game starts (Ryujinx's dlc.json: one entry per package, listing its content archives). A package for the
    /// same DLC replaces the earlier one. Returns how many DLC the game now has.
    @discardableResult
    static func installAddOn(_ file: URL, titleID: UInt64, base: UInt64, in data: URL = SwitchCore.dataDirectory) throws -> Int {
        // The content archives, without the metadata one (".cnmt.nca") that every package carries.
        let contents = packageFileNames(file).filter {
            let name = $0.lowercased()
            return name.hasSuffix(".nca") && !name.hasSuffix(".cnmt.nca")
        }
        guard !contents.isEmpty else { throw AddOnError() }
        let fm = FileManager.default
        let folder = data.appending(path: "dlc", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(hex(titleID)).nsp"
        let destination = folder.appending(path: name)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: file, to: destination)

        var names = addOnNames(forGame: base, in: data)
        names[titleID] = file.lastPathComponent
        let namesData = try? JSONSerialization.data(withJSONObject: Dictionary(uniqueKeysWithValues: names.map { (hex($0.key), $0.value) }),
                                                    options: [.prettyPrinted, .sortedKeys])

        let relative = "dlc/\(name)"
        var entries = installedAddOns(forGame: base, in: data).filter { $0.path != relative }
        entries.append(.init(path: relative, contents: contents, titleID: titleID))
        entries.sort { $0.titleID < $1.titleID }
        let url = addOnListURL(forGame: base, in: data)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(addOnList(entries).utf8).write(to: url, options: .atomic)
        try? namesData?.write(to: addOnNamesURL(forGame: base, in: data), options: .atomic)
        return entries.count
    }

    /// The names the game's DLC files had when they were added, by DLC title ID, kept for the game's page (the files
    /// themselves are renamed). DLC added before 1.0.6 has none.
    private static func addOnNamesURL(forGame base: UInt64, in data: URL) -> URL {
        data.appending(path: "games/\(hex(base))/dlc-names.json")
    }

    static func addOnNames(forGame base: UInt64, in data: URL = SwitchCore.dataDirectory) -> [UInt64: String] {
        guard let json = try? Data(contentsOf: addOnNamesURL(forGame: base, in: data)),
              let object = try? JSONSerialization.jsonObject(with: json) as? [String: String] else { return [:] }
        return Dictionary(object.compactMap { key, value in UInt64(key, radix: 16).map { ($0, value) } }, uniquingKeysWith: { a, _ in a })
    }

    struct AddOn: Equatable {
        let path: String
        let contents: [String]
        let titleID: UInt64
    }

    /// The game's DLC list as Texel wrote it (an unreadable list counts as empty).
    static func installedAddOns(forGame base: UInt64, in folder: URL = SwitchCore.dataDirectory) -> [AddOn] {
        guard let data = try? Data(contentsOf: addOnListURL(forGame: base, in: folder)),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { entry in
            guard let path = entry["path"] as? String, let ncas = entry["dlc_nca_list"] as? [[String: Any]] else { return nil }
            let contents = ncas.compactMap { ($0["path"] as? String).map { String($0.drop { $0 == "/" }) } }
            let id = ncas.first.flatMap { ($0["title_id"] as? NSNumber)?.uint64Value } ?? 0
            return AddOn(path: path, contents: contents, titleID: id)
        }
    }

    /// Written by hand so 64-bit title IDs keep every digit (the core reads them as unsigned 64-bit numbers).
    static func addOnList(_ entries: [AddOn]) -> String {
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let items = entries.map { entry in
            let ncas = entry.contents.map { content in
                "      {\n        \"path\": \(quoted("/" + content)),\n        \"title_id\": \(entry.titleID),\n        \"is_enabled\": true\n      }"
            }.joined(separator: ",\n")
            return "  {\n    \"path\": \(quoted(entry.path)),\n    \"dlc_nca_list\": [\n\(ncas)\n    ]\n  }"
        }
        return "[\n" + items.joined(separator: ",\n") + "\n]\n"
    }

    /// Takes every DLC of the game off, files and list.
    static func removeAddOns(forGame base: UInt64, in data: URL = SwitchCore.dataDirectory) {
        let fm = FileManager.default
        for addOn in installedAddOns(forGame: base, in: data) { try? fm.removeItem(at: data.appending(path: addOn.path)) }
        try? fm.removeItem(at: addOnListURL(forGame: base, in: data))
        try? fm.removeItem(at: addOnNamesURL(forGame: base, in: data))
    }

    // MARK: Adding from the game's page

    /// Installs an update or DLC package by its title ID: an update replaces the game's update, a DLC joins its DLC
    /// list. Add games and the game's "Updates and DLC" sheet both install through here.
    @discardableResult
    static func install(_ file: URL, titleID: UInt64, in data: URL = SwitchCore.dataDirectory) throws -> Kind {
        let kind = kind(forTitleID: titleID)
        switch kind {
        case .game: throw AddOnMismatch.isGame(.update)
        case .update(let base): try installUpdate(file, base: base, in: data)
        case .addOn(let base): try installAddOn(file, titleID: titleID, base: base, in: data)
        }
        return kind
    }

    /// Checks that a title ID is `slot` content for the game `base`; returns it. A base game, a file for another game
    /// or DLC given as an update (and the reverse) each get their own message.
    @discardableResult
    static func check(titleID: UInt64?, as slot: AddOnSlot, forGame base: UInt64) throws -> UInt64 {
        guard let titleID else { throw AddOnMismatch.unreadable }
        switch (kind(forTitleID: titleID), slot) {
        case (.game, _): throw AddOnMismatch.isGame(slot)
        case (.addOn, .update), (.update, .dlc): throw AddOnMismatch.wrongKind(slot)
        case (.update(let owner), .update), (.addOn(let owner), .dlc):
            guard owner == base else { throw AddOnMismatch.otherGame(slot) }
        }
        return titleID
    }

    /// Checks a picked file before anything is copied: its type, then its title ID. A cartridge image (.xci, .xcz) is a
    /// game, as Add games treats it.
    @discardableResult
    static func check(_ file: URL, as slot: AddOnSlot, forGame base: UInt64) throws -> UInt64 {
        switch file.pathExtension.lowercased() {
        case "nsp", "nsz": return try check(titleID: titleID(of: file), as: slot, forGame: base)
        case "xci", "xcz": throw AddOnMismatch.isGame(slot)
        default: throw AddOnMismatch.notSwitchPackage
        }
    }

    /// Adds a picked .nsp or .nsz as the game's update or one of its DLC: checks it belongs to the game, copies it into
    /// Texel's Switch folder (an .nsz is converted on the way, as at import) and installs it. Blocks, so call it off the
    /// main thread; `progress` gets 0…1. The picked file is left where it was.
    static func add(picked: URL, as slot: AddOnSlot, forGame base: UInt64, in data: URL = SwitchCore.dataDirectory,
                    engine: SwitchContentMetaReading? = contentMetaReader, progress: @escaping (Double) -> Void) throws {
        try AddOnInstall.withPickedItem(picked) { file in
            // A package whose name and contents don't say what it is is read again by the engine once it is an .nsp.
            do { try check(file, as: slot, forGame: base) } catch AddOnMismatch.unreadable {}
            let name = file.lastPathComponent
            if file.pathExtension.lowercased() == "nsp", isComplete(file) == false {
                throw AddOnInstall.Message(String(format: "%@ is incomplete or damaged: it's shorter than its own header says. Copy it again, or dump it again.".localized, name))
            }
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            let staging = try AddOnInstall.stagingFolder(in: data)
            defer { try? FileManager.default.removeItem(at: staging) }
            let staged: URL
            if SwitchCompressed.isContainer(file) {
                let size: Int64
                do { size = try SwitchCompressed.convertedSize(of: file) } catch let failure as SwitchCompressed.Failure {
                    throw AddOnInstall.Message(SwitchCompressed.message(for: failure, name: name))
                }
                try AddOnInstall.checkSpace(size, at: data, name: name)
                staged = staging.appending(path: SwitchCompressed.convertedName(for: file))
                do { try SwitchCompressed.convert(file, to: staged, progress: progress) } catch let failure as SwitchCompressed.Failure {
                    if failure.kind == .noSpace {
                        throw AddOnInstall.Message(ImportSession.notEnoughSpace(name, needed: size, free: ImportSession.freeSpace(at: data) ?? 0))
                    }
                    throw AddOnInstall.Message(SwitchCompressed.message(for: failure, name: name))
                }
            } else {
                let size = AddOnInstall.size(of: file)
                try AddOnInstall.checkSpace(size, at: data, name: name)
                staged = staging.appending(path: name)
                try AddOnInstall.copy(file, to: staged) { progress(size == 0 ? 1 : Double($0) / Double(size)) }
            }
            let id = try check(titleID: identify(staged, engine: engine)?.titleID, as: slot, forGame: base)
            try install(staged, titleID: id, in: data)
        }
    }

    /// The version in a package's name ("Game [0100…800][v196608].nsp" gives 196608).
    static func version(inName name: String) -> UInt32? {
        guard let match = name.range(of: #"\[v([0-9]+)\]"#, options: .regularExpression) else { return nil }
        return UInt32(name[match].dropFirst(2).dropLast())
    }

    /// A DLC's name for the game's page: its file name without the bracketed IDs and version, or its title ID.
    static func displayName(ofAddOn titleID: UInt64, fileName: String?) -> String {
        let cleaned = fileName.map {
            ($0 as NSString).deletingPathExtension
                .replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        } ?? ""
        return cleaned.isEmpty ? String(format: "%016llX", titleID) : cleaned
    }

    static func hasUpdate(forGame base: UInt64) -> Bool {
        FileManager.default.fileExists(atPath: metadataURL(forGame: base).path)
    }

    private static func hex(_ id: UInt64) -> String { String(format: "%016llx", id) }
}

// MARK: Library entries that are really an update or DLC

extension LibraryStore {
    /// What a Switch library entry really is, when it's an update or DLC imported as a game (before 1.0.6 a renamed
    /// update with no ticket was). Nil for a game, or when Texel can't tell. Blocking: may ask the engine.
    static func misfiledSwitchAddOn(_ file: URL, engine: SwitchContentMetaReading? = SwitchPackage.contentMetaReader)
        -> (titleID: UInt64, kind: SwitchPackage.Kind)? {
        guard let found = SwitchPackage.identify(file, engine: engine), found.kind != .game else { return nil }
        return found
    }

    /// Which of these Switch games (id, file) is the game `base`: read from names, package contents and the meta NCA
    /// header with the player's keys, never the engine. Blocking.
    static func switchGame(withBase base: UInt64, among games: [(id: Game.ID, file: URL)],
                           reader: SwitchContentMetaReading? = SwitchKeyedContentMeta(engine: nil)) -> Game.ID? {
        games.first { game in
            guard let found = SwitchPackage.identify(game.file, engine: reader) else { return false }
            return found.kind == .game && found.titleID == base
        }?.id
    }

    /// Moves a misfiled update or DLC out of the library and installs it for its game, as Add games now does. Only this
    /// entry leaves the library; its game, and any other entry, is never touched. Throws (and changes nothing) when the
    /// entry isn't an update or DLC, or the install fails.
    func moveSwitchAddOnToItsGame(_ game: Game, titleID: UInt64, in data: URL = SwitchCore.dataDirectory) throws {
        guard game.system == .nintendoSwitch, SwitchPackage.kind(forTitleID: titleID) != .game,
              games.contains(where: { $0.id == game.id }) else { throw AddOnMismatch.isGame(.update) }
        try SwitchPackage.install(fileURL(for: game), titleID: titleID, in: data)
        delete(game)
    }
}
