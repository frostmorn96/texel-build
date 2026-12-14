import Foundation

struct Game: Identifiable, Codable, Hashable {
    var id = UUID()
    /// The name the game came into the library with. Everything that identifies the game by name reads this one:
    /// known issues and compatibility (`<console>|title:<normalized>`), artwork lookups, cheats, sync, save exports and
    /// folder names. Screens show `displayTitle`.
    var title: String
    /// A name the player gave the game in the library (Rename), or nil for the original one. Kept beside `title`
    /// instead of replacing it, so Reset name brings the original back and nothing keyed by the title moves.
    /// Versions before 1.0.7 ignore the key and show the original title.
    var customTitle: String?
    var system: GameSystem
    /// Folder name inside the Games directory. Each game owns one folder so multi-file discs stay together.
    var folder: String
    /// The file a core should open (a .cue for disc images with tracks, otherwise the ROM itself).
    var fileName: String
    var sizeBytes: Int64
    var addedAt = Date()
    var lastPlayedAt: Date?
    var isFavorite = false
    /// The imported file's name without extension, used to match cover art.
    var originalName: String?
    /// Distinguishes an intentional second library entry with identical ROM bytes and separate saves.
    var syncCopyID: UUID?
    /// Set when a cover image exists on disk for this game.
    var coverUpdatedAt: Date?
    /// True for placeholder entries created by the `-seedDemoLibrary` launch argument.
    var isDemo = false

    /// The WebAssembly build of Play! for PS2 disc images without a BIOS. Off: on iOS 27 WebKit rejects its module
    /// ("WebAssembly.Module doesn't validate", 28 Nov 2026, iPhone 18 Pro), leaving a black screen. Without a BIOS,
    /// discs run on the native Play! core instead. `-ps2WebCore YES` turns it back on for testing a fixed build.
    var usesWebPS2Core: Bool {
        guard system == .ps2, ["iso", "bin"].contains((fileName as NSString).pathExtension.lowercased()) else { return false }
        guard UserDefaults.standard.bool(forKey: "ps2WebCore") else { return false }
        // Release builds don't carry the web core (playjs).
        guard Bundle.main.url(forResource: "playjs", withExtension: nil) != nil else { return false }
        return LibretroCore.Kind.playStation2 == .play
    }

    /// The game can rewind, keep save states and run fast. The Switch, Wii U and web PS2 players can't, so only the
    /// Touch controls and Game menu shortcuts work in them.
    var supportsStateShortcuts: Bool {
        system != .nintendoSwitch && system != .wiiu && !usesWebPS2Core
    }

    /// The game's name on screen: the player's own name for it if they gave one, otherwise its title.
    var displayTitle: String { customTitle ?? title }

    /// The longest name Rename keeps.
    static let customTitleLimit = 120

    /// What Rename stores for `name`: nil (the original title) when it is blank or the same as the original, otherwise
    /// the name on one line, without surrounding spaces, cut to `customTitleLimit` characters.
    static func customTitle(from name: String, original: String) -> String? {
        let oneLine = name.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = String(oneLine.prefix(customTitleLimit)).trimmingCharacters(in: .whitespaces)
        guard !kept.isEmpty, kept != original else { return nil }
        return kept
    }

    /// Whether the game shows up for a library search: by the name on screen or by its original title.
    func matches(search query: String) -> Bool {
        query.isEmpty || displayTitle.localizedCaseInsensitiveContains(query) || title.localizedCaseInsensitiveContains(query)
    }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}
