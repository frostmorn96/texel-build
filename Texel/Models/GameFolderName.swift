import Foundation

/// Names for the game folders players see in Files › On My iPhone › Texel › Games.
///
/// Each game owns one folder there. They used to be named with a UUID, so players couldn't tell which game was which
/// or find one after a transfer (support mail, Dec 2026). A folder is now named after its game, with a code that keeps
/// it unique: "Cuphead [0100A5C00D162000]" for a Switch game whose title ID can be read, otherwise
/// "Super Mario 64 [3F2A9C1B]". The library index (`Game.folder`) still decides which folder belongs to which game, so
/// nothing reads the name back; saves and settings are keyed by the game, not by its folder.
enum GameFolderName {
    /// Readable name for a game's folder. `code` is the part in brackets.
    static func readable(title: String, code: String) -> String {
        "\(cleaned(title)) [\(code)]"
    }

    /// The code in brackets: a Switch game's title ID when it can be read without keys, otherwise the first eight
    /// characters of `uuid` (the folder's old name, or a new one).
    static func code(system: GameSystem, file: URL?, uuid: String) -> String {
        if system == .nintendoSwitch, let file, let id = SwitchPackage.titleID(of: file),
           SwitchPackage.kind(forTitleID: id) == .game {
            return String(format: "%016llX", id)
        }
        return shortCode(uuid)
    }

    static func shortCode(_ uuid: String) -> String {
        String(uuid.replacingOccurrences(of: "-", with: "").prefix(8)).uppercased()
    }

    /// A name that isn't `taken`: the readable one, then with the UUID code, then numbered.
    static func available(title: String, system: GameSystem, file: URL?, uuid: String,
                          taken: (String) -> Bool) -> String {
        let preferred = readable(title: title, code: code(system: system, file: file, uuid: uuid))
        if !taken(preferred) { return preferred }
        let short = readable(title: title, code: shortCode(uuid))
        if !taken(short) { return short }
        for number in 2...999 {
            let numbered = "\(short) \(number)"
            if !taken(numbered) { return numbered }
        }
        return uuid
    }

    /// Folders from before 1.0.7 are named with a UUID. Only those are renamed: a folder that already has a readable
    /// name keeps it, even if the game's title changes later.
    static func isOldStyle(_ folder: String) -> Bool {
        UUID(uuidString: folder) != nil
    }

    /// Characters Files and other systems refuse or treat specially are replaced; no leading dot (a hidden folder,
    /// and refused by `SyncedGame.safePath`); at most 120 bytes, so the code and a number still fit in 255.
    static func cleaned(_ title: String) -> String {
        let refused = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var name = String(String.UnicodeScalarView(title.unicodeScalars.map { refused.contains($0) ? " " : $0 }))
        name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        while name.utf8.count > 120 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Game" : name
    }
}

extension LibraryStore {
    /// One planned rename, written to disk before any folder moves so an interrupted run can be put right.
    struct FolderRename: Codable, Equatable {
        let id: UUID
        let from: String
        let to: String
    }
}
