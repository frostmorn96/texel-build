import Foundation

/// Which of this device's save states were made on another device, as the last sync pass saw them.
///
/// Sync already knows it: every save's revision names the device that wrote it. That record is filed under a hash of
/// the game's files, which the screens that list saves can't afford to compute, so each pass leaves this short answer
/// filed under the library's own game ids.
struct SaveOrigins: Codable, Equatable {
    struct Origin: Codable, Equatable {
        /// The name the other device has in Settings › Cloud Sync.
        var device: String
        /// When that device made the save. Sync gives the file it installs this date, so a slot saved over on this
        /// device stops matching and loses its label.
        var date: Date
    }

    /// Library game id → slot name ("manual-3", "auto-12") → where it came from.
    var games: [String: [String: Origin]] = [:]

    init() {}

    /// The save states in a device's sync journal that another device wrote.
    init(journal: SyncJournal, writer: UUID) {
        for (key, slots) in journal.seen {
            guard let game = journal.installed[key] else { continue }
            for (name, revision) in slots
            where SyncSlot.isState(name) && revision.writer != writer && !revision.files.isEmpty && !revision.deviceName.isEmpty {
                games[game.uuidString, default: [:]][name] = Origin(device: revision.deviceName, date: revision.date)
            }
        }
    }

    /// The device `slot` was made on: nil for a save made here, or saved over here since it arrived.
    func device(for slot: SaveSlot) -> String? {
        guard let origin = games[slot.gameID.uuidString]?[slot.id],
              abs(origin.date.timeIntervalSince(slot.date)) < 1 else { return nil }
        return origin.device
    }

    // MARK: On disk

    static func url(support: URL = .applicationSupportDirectory) -> URL {
        support.appendingPathComponent("CloudSync", isDirectory: true).appendingPathComponent("SaveOrigins.json")
    }

    /// Nothing recorded yet reads as "every save was made here".
    static func load(support: URL = .applicationSupportDirectory) -> SaveOrigins {
        guard let data = try? Data(contentsOf: url(support: support)),
              let saved = try? JSONDecoder().decode(SaveOrigins.self, from: data) else { return SaveOrigins() }
        return saved
    }

    func save(support: URL = .applicationSupportDirectory) throws {
        let file = Self.url(support: support)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}
